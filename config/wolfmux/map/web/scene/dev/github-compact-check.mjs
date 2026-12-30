// Run with WOLFMUX_PREVIEW_CHROMIUM set (Node 20 also needs --experimental-websocket).
// MAP_WEB_ROOT can point at an archived checkout for the baseline measurement.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdir, mkdtemp, readFile, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { extname, join, resolve, sep } from 'node:path';
import { tmpdir } from 'node:os';
import { setTimeout as delay } from 'node:timers/promises';
import { openFixtureBrowser, visible } from '../../ui/dev/chromium-fixture.mjs';

const web = resolve(process.env.MAP_WEB_ROOT ?? 'config/wolfmux/map/web');
const output = process.env.MAP_SCREENSHOTS ? resolve(process.env.MAP_SCREENSHOTS) :
  await mkdtemp(join(tmpdir(), 'map-github-compact-'));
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

const teams = [
  ['Atlas', 'search'], ['Reef', 'labels'], ['Beacon', 'tides'], ['Lantern', 'shore'],
  ['Seabird', 'routes'], ['Windmill', 'charts'], ['Marina', 'pins'], ['Harbor', 'guide'],
].map(([name, role], index) => team(name, ['lead', role, ...Array.from({ length: 8 }, (_, i) => 'crew-' + (i + 1))], index === 7));
const alerts = [
  [17, 'atlas', 'search', 'failed', 2, ['checks']],
  [18, 'reef', 'labels', 'failed', 1, ['checks', 'changes']],
  [92, 'beacon', 'tides', 'failed', 2, ['checks']],
  [20, 'lantern', 'shore', 'failed', 1, ['checks', 'conflict']],
  [23, 'seabird', 'routes', 'none', 0, ['changes']],
  [76, 'windmill', 'charts', 'none', 0, ['conflict']],
  [38, 'marina', 'pins', 'failed', 1, ['checks']],
  [25, 'harbor', 'guide', 'failed', 1, ['checks', 'conflict']],
].map(([num, team, role, state, count, reasons]) => alert(pr(num, team, role, state, count), reasons));
teams[0].agents[0].state = 'stopped';
teams[3].agents[3].tasks = [{ id: 'blocked', title: 'Waiting for a chart', status: 'blocked', class: 'code' }];
teams[7].agents[2].approval = { since: checkedAt };
const snapshot = {
  at: checkedAt, served_at: checkedAt, stale_seconds: 0,
  projects: [{ id: project, name: 'Sample', teams }], problems: [], blocked: [],
  github: checked, recent_events: [], prs: alerts,
  trouble: [...alerts, { kind: 'approval', agent: teams[7].agents[2].id, team: teams[7].id,
    text: 'Permission requested', since: checkedAt }],
};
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


    if (file.endsWith('/scene/activity.js')) {
      // Hold the sample's age still, like Date.now below. After 60 s the agents would stop
      // counting as working, their island names get shorter, and the marks find other places.
      const running = 'origin + Math.max(0, clock - received)';
      const source = data.toString();
      if (!source.includes(running)) errors.push('The sample clock was not held still');
      data = source.replace(running, 'origin');
    }
    if (file.endsWith('/scene/labels.js')) {
      data = data.toString().replace(/^(  function draw\(items,.+\) \{)$/m, '$1\n    const measuredAt = performance.now();')
        .replace('    const sorted = [];', '    if (marks.length) window.fixtureRobots = [];\n    const sorted = [];')
        .replace('      if (body) reserveVisible(body);', '$&\n      if (body && marks.length) window.fixtureRobots.push(body);')
        .replace('const edge = camera.safeArea();', '$& window.githubMarkTestWarnings = markObstacles.map(projectBounds).filter(Boolean);')
        .replace('\n  }\n\n  function updateLeader(item', '\n    window.fixtureTimes?.push([measuredAt, performance.now() - measuredAt]);\n  }\n\n  function updateLeader(item');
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
const { send, evaluate, waitFor, errors, external, close } = await openFixtureBrowser(base, output);

const selector = '.wm-map-github-mark';
const waitForMarks = visible(selector) + '.filter(e=>getComputedStyle(e).visibility==="visible")';
const controlSelector = [
  '.bay-header', '.bay-controls', '.bay-alerts-entry', '.bay-render-menu', '.bay-footer', '.bay-drawer',
  '.wm-overview', '.wm-controls', '.wm-legend', '.wm-detail', '.wm-directory', '.wm-activity', '.wm-dock', '.map-coming',
].join(',');
async function shoot(name) {
  const shot = await send('Page.captureScreenshot', { format: 'png' });
  await writeFile(resolve(output, name + '.png'), Buffer.from(shot.data, 'base64'));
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
      if (window.fixtureRobots.some(robot=>overlap(r, robot, 0))) errors.push("robot "+tags[index].innerText);
      const tag = tags[index];
      if (tag.dataset.form === "compact") {
        const badge = tag.querySelector(".wm-map-github-compact small")?.textContent;
        if (!/^\\d+ alerts?$/.test(badge) || !tag.getAttribute("aria-label").includes(badge)) {
          errors.push("missing accessible compact count "+tag.innerText);
        }
        if (tag.role !== "img" || getComputedStyle(tag).pointerEvents !== "none") {
          errors.push("compact mark intercepts input "+tag.innerText);
        }
      }
      if (warnings.some(warning=>overlap(r, warning, 8))) errors.push("scene warning "+tags[index].textContent);
      if (rects.slice(index+1).some(mark=>overlap(r, mark, 8))) errors.push("marks "+tags[index].textContent);
    }
    return {errors, warningCount:warnings.length, marks:tags.map(n=>({text:n.innerText, form:n.dataset.form ?? "full", label:n.getAttribute("aria-label"), top:n.getBoundingClientRect().top,
      side:n.dataset.side, kind:n.dataset.kind}))};
  })()`);
}
async function openSnapshot(theme, width, label) {
  await send('Emulation.setDeviceMetricsOverride', { width, height: 900, deviceScaleFactor: 1, mobile: false });
  await send('Page.navigate', { url: base + '/?theme=' + theme + '&proof=' + label + '#key=proof' });
  const alerts = visible(theme === 'islands' ? '.map-alerts-entry' : '.bay-alerts-entry');
  await waitFor(alerts + '.length > 0');
}

const islandRotations = [[34, 20], [34, -20], [34, 30], [-53, -17]].map(([x, y]) => ['rotate', x, y]);
const compactViews = {
  'islands-1440': islandRotations,
  'islands-390': [...islandRotations, ['zoom', 150], ['rotate', -30, 18]],
  'archipelago-390': [-130, -160, -175, 160].map((delta) => ['zoom', delta]),
};

async function moveCamera(width, [kind, dx, dy]) {
  const x = Math.floor(width / 2), y = 470;
  if (kind === 'zoom') {
    await send('Input.dispatchMouseEvent', { type: 'mouseWheel', x, y, deltaX: 0, deltaY: dx });
  } else {
    const pointer = { x, y, button: 'left', clickCount: 1, modifiers: kind === 'rotate' ? 8 : 0 };
    await send('Input.dispatchMouseEvent', { ...pointer, type: 'mousePressed', buttons: 1 });
    const moved = { ...pointer, x: x + dx, y: y + dy };
    await send('Input.dispatchMouseEvent', { ...moved, type: 'mouseMoved', buttons: 1 });
    await send('Input.dispatchMouseEvent', { ...moved, type: 'mouseReleased' });
  }
  await delay(600);
}

try {
  await send('Runtime.enable');
  await send('Page.enable');
  await send('Network.enable');
  await send('Page.addScriptToEvaluateOnNewDocument', { source: 'Date.now=()=>'+now });
  for (const theme of ['islands', 'archipelago']) {
    for (const width of [1440, 390]) {
      await openSnapshot(theme, width, theme + '-' + width);
      await waitFor('document.querySelectorAll(".wm-map-github-mark").length===8 && window.fixtureRobots?.length>=75');
      await delay(1800);
      const layout = await checkGeometry();
      assert.deepEqual(layout.errors, []);
      await shoot(theme+'-'+width+'-crowded');
      await evaluate('window.fixtureTimes = []');
      await waitFor('window.fixtureTimes.length >= 35');
      const times = (await evaluate('window.fixtureTimes')).slice(0, 35);
      await evaluate('window.fixtureTimes = undefined');
      const values = times.map(([, cost]) => cost).sort((a, b) => a - b);
      console.log(theme, width, JSON.stringify({ agents: 80, possible: 8, ...layout, samples: times.length,
        median: values[17], p95: values[32], robotBounds: await evaluate('window.fixtureRobots.length') }));
      const cameraMoves = compactViews[theme + '-' + width];
      if (!process.env.MAP_WEB_ROOT && cameraMoves) {
        // A walking agent's name can stop under the pointer. It takes the wheel or drag
        // from the canvas, and the scripted camera then ends somewhere else.
        await evaluate(`document.head.append(Object.assign(document.createElement('style'), {
          textContent: '.wm-map-label, .wm-map-themed-label { pointer-events: none !important; }' })) ?? true`);
        for (const move of cameraMoves) await moveCamera(width, move);
        // Agents keep walking, so the room for a mark can open just after the camera stops.
        await waitFor(waitForMarks + '.some(e=>e.dataset.form==="compact")');
        const narrow = await checkGeometry();
        assert.deepEqual(narrow.errors, []);
        const compact = narrow.marks.find(({ form }) => form === 'compact');
        assert.ok(compact, `${theme} at ${width}px has a constrained mark that fits compactly`);
        await shoot(theme+'-'+width+'-compact');
        for (const dx of [5, -5]) {
          await moveCamera(width, ['pan', dx, 0]);
          const moved = await checkGeometry();
          assert.deepEqual(moved.errors, []);
          const same = moved.marks.find(({ label }) => label === compact.label);
          assert.equal(same?.form, 'compact', 'small camera movement must preserve the compact form');
          assert.equal(same?.side, compact.side, 'small camera movement must preserve the slot');
        }
        console.log(theme, width, compact.label, 'kept its compact form and slot through two 5px pans');
      }
    }
  }
  assert.deepEqual(errors, []);
  assert.deepEqual([...external], []);
} finally {
  await close();
  server.close();
}
