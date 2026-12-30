// The map picture goes away with its WebGL context and comes back with it, in both themes.
// Run with WOLFMUX_PREVIEW_CHROMIUM set (Node 20 also needs --experimental-websocket).
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { extname, join, resolve, sep } from 'node:path';
import { openFixtureBrowser } from './chromium-fixture.mjs';

const web = resolve(import.meta.dirname, '../..');
const types = { '.css': 'text/css', '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript' };
const at = new Date().toISOString();
const agent = (role) => ({ id: 'sample/web/' + role, role, kind: role, model: 'gpt', state: 'running',
  context_percent: 31, wrote_at: at, tasks: [] });
const answers = {
  '/api/snapshot': { at, served_at: at, stale_seconds: 0, problems: [], blocked: [], recent_events: [], prs: [], trouble: [],
    projects: [{ id: 'sample', name: 'Sample', teams: [{ id: 'sample/web', name: 'Atlas', is_hub: true, state: 'running',
      counts: { open: 0, in_progress: 0 }, agents: [agent('lead'), agent('worker')] }] }] },
  '/api/events': { cursor: null, events: [] },
  '/api/asks': { asks: [], count: 0 },
};

const server = createServer(async (req, res) => {
  const path = new URL(req.url, 'http://127.0.0.1').pathname;
  if (path.startsWith('/api/')) {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(answers[path] ?? {}));
    return;
  }
  try {
    const file = path === '/' ? resolve(web, 'index.html') : resolve(web, path.replace(/^\/assets\//, ''));
    if (!file.startsWith(web + sep)) throw new Error('Outside static files');
    const data = await readFile(file);
    res.writeHead(200, { 'Content-Type': types[extname(file)] ?? 'application/octet-stream' });
    res.end(data);
  } catch {
    res.writeHead(404);
    res.end();
  }
});
server.listen(0, '127.0.0.1');
await once(server, 'listening');
const base = 'http://127.0.0.1:' + server.address().port;
const output = await mkdtemp(join(tmpdir(), 'map-scene-lost-'));
const { send, evaluate, waitFor, close } = await openFixtureBrowser(base, output);

const marked = 'document.querySelector("#scene").classList.contains("wm-scene-unavailable")';
const look = () => evaluate(`(() => {
  const canvas = document.querySelector('#scene canvas');
  return { shown: canvas.getClientRects().length > 0, lost: canvas.getContext('webgl2').isContextLost(),
    message: document.body.innerText.includes('WebGL') };
})()`);

try {
  await send('Page.enable');
  for (const theme of ['archipelago', 'islands']) {
    await send('Page.navigate', { url: base + '/?theme=' + theme + '&proof=' + theme + '#key=proof' });
    await waitFor(`location.search.includes("proof=${theme}") && document.querySelector("#scene canvas")?.getClientRects().length > 0`);
    assert.deepEqual(await look(), { shown: true, lost: false, message: false }, theme + ' starts with its picture');
    await evaluate(`window.contextControl = document.querySelector('#scene canvas').getContext('webgl2').getExtension('WEBGL_lose_context');
      window.contextControl.loseContext()`);
    await waitFor(marked);
    assert.deepEqual(await look(), { shown: false, lost: true, message: true },
      theme + ' hides the empty canvas and says why');
    await evaluate('window.contextControl.restoreContext()');
    await waitFor('!' + marked);
    assert.deepEqual(await look(), { shown: true, lost: false, message: false }, theme + ' shows its picture again');
    console.log('  pass  ' + theme + ' hides a lost canvas and shows it again');
  }
} finally {
  await close();
  server.close();
  await rm(output, { recursive: true, force: true });
}
