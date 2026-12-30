// Run from the repository root with WOLFMUX_PREVIEW_CHROMIUM pointing to a
// Chromium executable. On Node 20, add --experimental-websocket.
// MAP_SCREENSHOTS may point to a temporary directory for PNG evidence.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdir, mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { createServer } from 'node:http';
import { extname, join, resolve, sep } from 'node:path';
import { tmpdir } from 'node:os';
import { setTimeout as delay } from 'node:timers/promises';

const web = resolve('config/wolfmux/map/web');
const output = process.env.MAP_SCREENSHOTS ? resolve(process.env.MAP_SCREENSHOTS) :
  await mkdtemp(join(tmpdir(), 'map-github-marks-'));
const chrome = process.env.WOLFMUX_PREVIEW_CHROMIUM;
assert.ok(chrome, 'Set WOLFMUX_PREVIEW_CHROMIUM to an installed Chromium executable');
assert.equal(typeof WebSocket, 'function', 'This check needs the Node WebSocket API');
await mkdir(output, { recursive: true });

const now = Date.parse('2026-01-15T10:00:00Z');
const checkedAt = new Date(now).toISOString();
const project = 'sample';
const repo = 'example-org/sample';
const agentId = (team, name) => project + '/' + team + '/' + name;
const agent = (team, role, extra = {}) => ({
  id: agentId(team, role), role, kind: role === 'lead' ? 'lead' : 'worker',
  model: 'gpt', state: 'running', context_percent: 31, wrote_at: checkedAt,
  tasks: [{ id: 't1', title: 'Map work', status: 'in_progress', class: 'code' }], ...extra,
});
const team = (name, roles, hub = false) => ({
  id: project + '/' + name.toLowerCase(), name, is_hub: hub, state: 'running',
  counts: { open: roles.length, in_progress: roles.length },
  agents: roles.map((role) => agent(name.toLowerCase(), role,
    role === 'watch' ? { approval: { since: checkedAt } } : {})),
});
const pr = (number, team, role, state, failed = 0) => ({
  project, repo, number, team: team ? project + '/' + team : null, agent: role ? agentId(team, role) : null,
  title: 'Example PR ' + number, state: 'open', url: 'https://github.com/' + repo + '/pull/' + number,
  draft: false, checked_at: checkedAt, checks: { state, failed }, review: 'none', conflict: 'no',
});
const alert = (pr, reasons) => ({ ...pr, kind: 'github_pr', key: 'pr-' + pr.number, text: pr.title, reasons });
const checked = { on: true, state: 'ok', checked_at: checkedAt, repos: [{ project, repo, state: 'ok', checked_at: checkedAt }] };
const original = {
  at: checkedAt, projects: [{
    id: project, name: 'Sample',
    teams: [
      team('Harbor', ['lead', 'tides', 'watch', 'wind', 'wood'], true),
      team('Atlas', ['lead', 'search', 'tools', 'ward']),
      team('Lantern', ['lead', 'shore', 'sweep', 'yards']),
    ],
  }], problems: [], blocked: [], github: checked, recent_events: [],
  prs: [pr(184, 'atlas', 'search', 'failed', 2), pr(212, 'lantern', 'shore', 'none'),
    pr(213, 'harbor', 'tides', 'passed'), pr(214, null, null, 'failed', 1)],
};
original.trouble = [alert(original.prs[0], ['checks']), alert(original.prs[1], ['changes', 'conflict']),
  alert(original.prs[3], ['checks']), { kind: 'approval', agent: agentId('harbor', 'watch'),
    team: 'sample/harbor', text: 'Permission requested', since: checkedAt }];
let snapshot = original;
const server = createServer(async (req, res) => {
  const path = new URL(req.url, 'http://127.0.0.1').pathname;
  if (path.startsWith('/api/')) {
    const response = { '/api/snapshot': snapshot, '/api/events': { cursor: null, events: [] }, '/api/asks': { asks: [], count: 0 } };
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(response[path] ?? {}));
    return;
  }
  try {
    const file = path === '/' ? resolve(web, 'index.html') : resolve(web, path.replace(/^\/assets\//, ''));
    if (!file.startsWith(web + sep)) throw new Error('Outside static files');
    let data = await readFile(file);
    if (file.endsWith('/scene/index.js') || file.endsWith('/scene/themed-scene.js')) {
      // Observe camera movement in the fixture without adding production test APIs.
      data = data.toString().replace(/renderer.render\((world|scene), camera.camera\);/,
        '$& window.githubMarkTestView = { position: camera.camera.position.toArray(), span: camera.viewSize() };');
    }
    if (file.endsWith('/scene/labels.js')) {
      data = data.toString().replace('const edge = camera.safeArea();',
        '$& window.githubMarkTestWarnings = markObstacles.map(projectBounds).filter(Boolean);');
    }
    const types = { '.css': 'text/css', '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript' };
    res.writeHead(200, { 'Content-Type': types[extname(file)] ?? 'text/plain' });
    res.end(data);
  } catch {
    res.writeHead(404);
    res.end();
  }
});
server.listen(0, '127.0.0.1');
await once(server, 'listening');
const base = 'http://127.0.0.1:' + server.address().port;
const profile = await mkdtemp(join(output, 'chromium-profile-'));
const browser = spawn(chrome, ['--remote-debugging-port=0', '--disable-background-networking', '--enable-unsafe-swiftshader',
  '--user-data-dir=' + profile, 'about:blank']);
const version = await new Promise((done, fail) => {
  let output = '';
  browser.stderr.on('data', (chunk) => {
    output += chunk;
    const url = output.match(/DevTools listening on (ws:\/\/[^\s]+)/)?.[1];
    if (url) done(new URL(url));
  });
  browser.once('error', fail);
  browser.once('exit', (code) => fail(new Error('Chromium exited ' + code + '\n' + output)));
});
const targets = await (await fetch('http://' + version.host + '/json/list')).json();
const ws = new WebSocket(targets.find(({ type }) => type === 'page').webSocketDebuggerUrl);
await once(ws, 'open');
let id = 0;
const pending = new Map();
const errors = [];
const external = new Set();
ws.addEventListener('message', ({ data }) => {
  const message = JSON.parse(data);
  if (message.id) {
    const { done, fail } = pending.get(message.id);
    pending.delete(message.id);
    if (message.error) fail(new Error(JSON.stringify(message.error)));
    else done(message.result);
  }
  if (message.method === 'Runtime.exceptionThrown') errors.push(message.params.exceptionDetails.exception?.description);
  if (message.method === 'Network.requestWillBeSent') {
    const { url } = message.params.request;
    if (url.startsWith('http') && !url.startsWith(base + '/')) external.add(url);
  }
});
function send(method, params) {
  const request = ++id;
  return new Promise((done, fail) => {
    pending.set(request, { done, fail });
    ws.send(JSON.stringify({ id: request, method, params }));
  });
}
async function evaluate(expression) {
  const response = await send('Runtime.evaluate', { expression, returnByValue: true });
  if (response.exceptionDetails) throw new Error(response.exceptionDetails.exception.description);
  return response.result.value;
}
async function waitFor(expression) {
  for (let attempt = 0; attempt < 200; attempt += 1) {
    if (await evaluate(expression)) return;
    await delay(100);
  }
  throw new Error('Timed out: ' + expression + '\n' + (await evaluate('document.body.innerText')).slice(0, 2400));
}
const visible = (sel) => '[...document.querySelectorAll(' + JSON.stringify(sel) + ')].filter(e=>e.getClientRects().length)';

async function pointerOnMark() {
  return evaluate(`(() => {
    const mark = ${waitForMarks}.find(node => node.dataset.kind === 'alert');
    const rect = mark.getBoundingClientRect();
    const x = Math.round(rect.x + rect.width / 2);
    const y = Math.round(rect.y + rect.height / 2);
    return { x, y, title: mark.title, canvas: document.elementFromPoint(x, y) === document.querySelector('canvas') };
  })()`);
}

async function checkInput(theme) {
  await openSnapshot(theme, 1440, 'wheel');
  await waitFor(waitForMarks + '.some(node=>node.dataset.kind==="alert")');
  const mouse = await pointerOnMark();
  assert.ok(mouse.canvas, 'a mark must leave the canvas as the input target');
  const { x, y } = mouse;
  await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
  await waitFor('document.querySelector("canvas").title === ' + JSON.stringify(mouse.title));
  await evaluate('document.querySelector("canvas").addEventListener("click", () => window.githubMarkTestClicked = true, { once: true })');
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', buttons: 1, clickCount: 1 });
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
  await waitFor('window.githubMarkTestClicked === true');
  const span = await evaluate('window.githubMarkTestView.span');
  await send('Input.dispatchMouseEvent', { type: 'mouseWheel', x, y, deltaX: 0, deltaY: -160 });
  await waitFor('Math.abs(window.githubMarkTestView.span - ' + span + ') > 0.1');

  await openSnapshot(theme, 1440, 'drag');
  await waitFor(waitForMarks + '.some(node=>node.dataset.kind==="alert")');
  const start = await pointerOnMark();
  assert.ok(start.canvas);
  const position = await evaluate('window.githubMarkTestView.position');
  const moveX = start.x + 40;
  const moveY = start.y + 30;
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x: start.x, y: start.y, button: 'left', buttons: 1, clickCount: 1 });
  await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: moveX, y: moveY, button: 'left', buttons: 1 });
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: moveX, y: moveY, button: 'left', clickCount: 1 });
  await waitFor('window.githubMarkTestView.position.some((value,index)=>Math.abs(value-' + JSON.stringify(position) + '[index])>0.1)');
  console.log(theme, 'marks preserve tooltip, canvas click, wheel zoom and drag');
}

const screenshots = [];
const selector = '.wm-map-github-mark';
const waitForMarks = visible(selector) + '.filter(e=>getComputedStyle(e).visibility==="visible")';
const controlSelector = [
  '.bay-header', '.bay-controls', '.bay-alerts-entry', '.bay-render-menu', '.bay-footer', '.bay-drawer',
  '.wm-overview', '.wm-controls', '.wm-legend', '.wm-detail', '.wm-directory', '.wm-activity', '.wm-dock', '.map-coming',
].join(',');
async function shoot(name) {
  const shot = await send('Page.captureScreenshot', { format: 'png' });
  await writeFile(resolve(output, name + '.png'), Buffer.from(shot.data, 'base64'));
  screenshots.push(name);
}
async function checkGeometry() {
  return evaluate(`(() => {
    const tags = ${waitForMarks};
    const occupied = [...document.querySelectorAll(${JSON.stringify(controlSelector)})]
      .filter(n=>!n.hidden&&getComputedStyle(n).visibility!=="hidden").map(n=>n.getBoundingClientRect())
      .filter(r=>r.width&&r.height);
    const names = [...document.querySelectorAll(".wm-map-label,.wm-map-themed-label")]
      .filter(n=>getComputedStyle(n).visibility==="visible").map(n=>n.getBoundingClientRect());
    const warnings = window.githubMarkTestWarnings;
    const rects=tags.map(n=>n.getBoundingClientRect());
    const overlap=(a,b,gap)=>a.left<b.right+gap-0.01&&a.right>b.left-gap+0.01&&a.top<b.bottom+gap-0.01&&a.bottom>b.top-gap+0.01;
    const errors=[];
    for (const [index,r] of rects.entries()) {
      if (occupied.some(control=>overlap(r, control, 8))) errors.push("controls "+tags[index].textContent);
      if (names.some(name=>overlap(r, name, 8))) errors.push("names "+tags[index].textContent);
      if (warnings.some(warning=>overlap(r, warning, 8))) errors.push("scene warning "+tags[index].textContent);
      if (rects.slice(index+1).some(mark=>overlap(r, mark, 8))) errors.push("marks "+tags[index].textContent);
    }
    return {errors, warningCount:warnings.length, marks:tags.map(n=>({text:n.textContent, label:n.getAttribute("aria-label"), top:n.getBoundingClientRect().top,
      side:n.dataset.side, kind:n.dataset.kind}))};
  })()`);
}
async function openSnapshot(theme, width, label) {
  await send('Emulation.setDeviceMetricsOverride', { width, height: 900, deviceScaleFactor: 1, mobile: false });
  await send('Page.navigate', { url: base + '/?theme=' + theme + '&proof=' + label + '#key=proof' });
  const alerts = visible(theme === 'islands' ? '.map-alerts-entry' : '.bay-alerts-entry');
  await waitFor(alerts + '.length > 0');
}
try {
  await send('Runtime.enable');
  await send('Page.enable');
  await send('Network.enable');
  await send('Page.addScriptToEvaluateOnNewDocument', { source: 'window.proofNow='+now+'; Date.now=()=>window.proofNow;' });
  for (const theme of ['islands', 'archipelago']) {
    for (const width of [320, 390, 768, 1024, 1440]) {
      snapshot = original;
      await openSnapshot(theme, width, width);
      await waitFor('document.querySelectorAll("'+selector+'").length===3');
      await delay(750);
      const layout = await checkGeometry();
      assert.deepEqual(layout.errors, []);
      if (theme === 'islands') assert.equal(layout.warningCount, 1, 'the lighthouse must reach the label placer');
      assert.equal(await evaluate('document.querySelectorAll("'+selector+'[data-kind=alert]").length'), 2);
      assert.equal(await evaluate('document.querySelector("'+selector+'[data-kind=passed]").getAttribute("aria-label")'), 'tides · Checks passed');
      assert.ok(await evaluate('document.body.innerText.includes("Approvals and alerts (4)")'));
      await waitFor('document.querySelector(' + JSON.stringify('button[aria-label^="What needs me"]') + ')!==null');
      if (width >= 768) {
        assert.ok(layout.marks.some(m=>m.label.includes('#184')), 'search must have a slot');
        assert.ok(layout.marks.some(m=>m.label.includes('#212')), 'shore must have a slot');
        if (width >= 1024) assert.ok(layout.marks.some(m=>m.kind==='passed'), 'tides must have a slot');
      }
      await shoot(theme+'-'+width+'-default');
      console.log(theme, width, JSON.stringify(layout));
      if (width <= 390 && !layout.marks.some(mark=>mark.kind==='alert')) {
        snapshot = { ...original, projects: [{ ...original.projects[0], teams: [team('Atlas', ['search'])] }] };
        await openSnapshot(theme, width, width + '-single');
        await waitFor(waitForMarks + '.length > 0');
        assert.deepEqual((await checkGeometry()).errors, []);
        await shoot(theme+'-'+width+'-single-island');
      }
      if (width === 1440 && !layout.marks.some(mark=>mark.kind==='passed')) {
        snapshot = { ...original, projects: [{ ...original.projects[0], teams: [team('Harbor', ['tides'], true)] }] };
        await openSnapshot(theme, width, width + '-single-pass');
        await waitFor(waitForMarks + '.some(n=>n.dataset.kind==="passed")');
        assert.deepEqual((await checkGeometry()).errors, []);
        await shoot(theme+'-'+width+'-quiet-tick');
      }
    }

    await checkInput(theme);

    const extra = Array.from({ length: 5 }, (_, index) => team('Team' + index, Array.from({length: 13}, (_, slot) => slot === 0 ? 'lead' : 'crew-' + slot)));
    const extraPrs = extra.flatMap((entry, index) => entry.agents.slice(1, 6)
      .map((member, slot) => pr(300 + index * 10 + slot, entry.name.toLowerCase(), member.role, (slot % 2) ? 'passed' : 'failed', 1)));
    snapshot = { ...original, projects: [{ ...original.projects[0], teams: [...original.projects[0].teams, ...extra] }],
      prs: [...original.prs, ...extraPrs], trouble: [...original.trouble, ...extraPrs.filter(p=>p.checks.state==='failed').map(p=>alert(p,['checks']))] };
    await openSnapshot(theme, 1440, 'crowded');
    await waitFor('document.querySelectorAll("'+selector+'").length>20');
    await delay(650);
    const crowd = await checkGeometry();
    assert.deepEqual(crowd.errors, []);
    const total = await evaluate('document.querySelectorAll("'+selector+'").length');
    assert.ok(crowd.marks.length < total, 'crowded fixture omits some marks');
    await shoot(theme+'-1440-crowded');
    await send('Input.dispatchMouseEvent', { type: 'mousePressed', x: 1150, y: 560, button: 'left', buttons: 1, clickCount: 1 });
    for (const y of [535, 510, 485, 460]) {
      await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: 1150, y, button: 'left', buttons: 1 });
      await delay(30);
    }
    await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: 1150, y: 460, button: 'left', clickCount: 1 });
    await delay(550);
    await evaluate("window.getSelection()?.removeAllRanges()");
    const nearTop = await checkGeometry();
    assert.deepEqual(nearTop.errors, []);
    await shoot(theme+'-1440-panned');
    const counts = { total, alerts: crowd.marks.filter(mark=>mark.kind==='alert').length,
      ticks:crowd.marks.filter(mark=>mark.kind==='passed').length, pannedTop: nearTop.marks.map(m=>Math.round(m.top)) };
    console.log(theme, 'crowded:', JSON.stringify(counts), 'PR 334:', crowd.marks.find(m=>m.label.includes('#334'))?.label ?? 'omitted');

    snapshot = { ...original, github: { ...original.github, repos: [{ ...original.github.repos[0], state: 'unreachable' }] } };
    await openSnapshot(theme, 1440, 'failed-read');
    await waitFor('document.querySelectorAll("'+selector+'").length===2');
    assert.equal(await evaluate('document.querySelector("'+selector+'[data-kind=passed]")'), null);
    await evaluate('window.proofNow+=8*60*1000');
    await waitFor('document.querySelector("'+selector+'").textContent.includes("Last checked 8 min ago")');
    await shoot(theme+'-1440-stale');
    const alertControl = visible(theme === 'islands' ? '.map-alerts-entry' : '.bay-alerts-entry');
    await evaluate(alertControl+'[0].click()');
    const cards = visible('.map-commands-task');
    await waitFor(cards+'.length===4');
    assert.match(await evaluate(cards+'[0].innerText'), /Permission requested/);
    assert.equal(await evaluate(visible('.map-commands-task .map-github-row')+'.length'), 3);
    console.log(theme, 'failed-read alerts retained without a tick; drawer count matches three PRs and an approval');
  }
  assert.deepEqual(errors, []);
  assert.deepEqual([...external], []);
  console.log('No page errors or external requests. Screenshots in ' + output + ': ' + screenshots.join(', '));
} finally {
  ws.close();
  browser.kill();
  await once(browser, 'exit');
  await rm(profile, { recursive: true, force: true });
  server.close();
}
