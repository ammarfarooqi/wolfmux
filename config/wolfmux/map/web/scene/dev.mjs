// Optional development check from the repository root. Set PLAYWRIGHT to an
// installed Playwright entry module and MAP_SCREENSHOTS to an output directory:
// PLAYWRIGHT="$PWD/.scene-kit/node_modules/playwright/index.mjs" \
// MAP_SCREENSHOTS="$PWD/.scene-kit" node config/wolfmux/map/web/scene/dev.mjs
import assert from 'node:assert/strict';
import { readFile, mkdir } from 'node:fs/promises';
import { createServer } from 'node:http';
import { resolve, join, extname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createLayout } from './layout.js';
import { performanceFixture } from './dev/performance-fixture.mjs';
import { verifyModes } from './dev/modes-proof.mjs';
import { verifyFigures } from './dev/figures-proof.mjs';
import { verifyHeroes } from './dev/heroes-proof.mjs';
import { verifyBeasts } from './dev/beasts-proof.mjs';
import { verifyCompactFinish } from './dev/compact-finish-proof.mjs';
import { installMotionCapture, motionCaptureOptions, verifyHidden, verifyMotion } from './dev/motion-proof.mjs';

const motionProof = process.env.MAP_MOTION_PROOF === '1';
const motionReplay = process.env.MAP_MOTION_REPLAY === '1';
const coastPanelWeb = process.env.MAP_COAST_WEB;
const figuresProof = process.env.MAP_FIGURE_PROOF === '1';
const heroProof = process.env.MAP_HERO_PROOF === '1';
const beastProof = process.env.MAP_BEAST_PROOF === '1';
const modesProof = figuresProof || heroProof || beastProof || process.env.MAP_MODES_PROOF === '1';
const archipelago = modesProof || motionProof || motionReplay || process.env.MAP_THEME === 'archipelago';
const islands = archipelago || process.env.MAP_THEME === 'islands';
const panelFiles = process.env.MAP_PANEL_DIR;
const profile = process.env.MAP_PROFILE === '1';
const snapshotFile = process.env.MAP_SNAPSHOT;
const startup = process.env.MAP_STARTUP;
const demoKey = 'generated-browser-fixture-key';
const fixture = {
  at: new Date().toISOString(),
  stale_seconds: 0,
  problems: [],
  trouble: [],
  projects: [],
};

function project(id, names, workers, running) {
  const teams = names.map((name) => {
    const idFor = (role) => `${id}/${name}/${role}`;
    return {
      id: `${id}/${name}`, name, is_hub: name === 'cto', founder: null,
      state: running ? 'running' : 'stopped',
      agents: Array.from({ length: workers + 1 }, (_, i) => {
        const role = i === 0 ? 'lead' : ['build', 'web', 'data', 'review', 'ops', 'research', 'test', 'docs', 'release', 'design'][i - 1] ?? `worker-${i}`;
        return {
          id: idFor(role), role, kind: i === 0 ? 'lead' : 'worker',
          state: running && i !== 6 ? 'running' : 'stopped', model: 'demo',
          branch: null, context_percent: null, cpu_percent: null, rss_kb: null,
          wrote_at: null, tasks: [],
        };
      }),
    };
  });
  return { id, teams };
}

fixture.projects = [
  project('demo', ['cto', 'atlas', 'orchard', 'platform', 'release', 'studio', 'support', 'tooling', 'web'], 10, true),
  project('second', ['labs'], 0, true),
  project('quiet', ['archive', 'old tooling'], 1, false),
];
if (islands) {
  fixture.at = '2026-12-29T12:00:00.000Z';
  fixture.projects = [
    project('demo', ['cto', 'atlas', 'orchard', 'platform', 'release', 'studio', 'support'], 12, true),
    project('quiet', ['archive', 'old tooling'], 1, false),
  ];
  const last = fixture.projects[0].teams.at(-1);
  last.agents.splice(12, 1, ...project('demo', [last.name], 15, true).teams[0].agents.slice(12));
  const work = ['code', 'security', 'design', 'mechanical', 'reading', 'writing', 'review'];
  const models = ['fable', 'opus', 'gpt', 'sonnet', 'haiku'];
  const verbs = ['Build', 'Review', 'Design', 'Install', 'Search', 'Write', 'Check'];
  fixture.projects[0].teams.forEach((team, teamIndex) => {
    team.counts = { open: 3, in_progress: 4, blocked: 1, review: 2, done_today: 3 };
    team.agents.forEach((agent, index) => {
      agent.state = index < (teamIndex < 4 ? 6 : 7) ? 'running' : 'stopped';
      agent.model = models[index % models.length];
      agent.context_percent = (index * 17 + teamIndex * 29) % 100;
      agent.tasks = [{
        title: `${verbs[teamIndex]} the ${team.name} handoff for the next release`,
        class: work[teamIndex], status: index === 1 ? 'blocked' : 'in_progress',
        priority: 'p2', since: fixture.at,
      }];
      agent.approval = index === 2 ? { since: fixture.at } : null;
      agent.wrote_at = index % 2 ? null : fixture.at;
    });
  });
}

const source = 'demo/release/lead';
const destination = 'demo/atlas/build';
fixture.trouble = [
  { kind: 'blocked', agent: destination, team: 'demo/atlas', text: 'Awaiting a review', since: null, count: null },
  { kind: 'approval', agent: 'demo/studio/lead', team: 'demo/studio', text: 'Approval requested', since: null, count: null },
  { kind: 'lead_down', agent: 'demo/platform/lead', team: 'demo/platform', text: 'Lead stopped', since: null, count: null },
  { kind: 'human_mail', agent: null, team: null, text: 'New human mail', since: null, count: 2 },
];
const platform = fixture.projects[0].teams.find(({ name }) => name === 'platform');
platform.agents[0].state = 'stopped';
if (islands) {
  platform.agents[6].state = 'running';
  const demoAgents = fixture.projects[0].teams.flatMap(({ agents }) => agents);
  assert.equal(demoAgents.filter(({ state }) => state === 'running').length, 45);
  assert.equal(demoAgents.filter(({ state }) => state === 'stopped').length, 49);
}

const layout = createLayout();
const original = layout(fixture);
assert.equal(original.seats.size, islands ? 95 : 101);
assert.equal(original.quiet.teams.length, 2);
assert.equal(original.hub.x, 0);
assert.ok(original.hub.seats.some(({ isHuman }) => isHuman));
const altered = structuredClone(fixture);
altered.projects[0].teams[1].agents.splice(4, 1);
altered.projects[0].teams.reverse();
altered.projects.unshift(project('new', ['added'], 2, true));
const changed = layout(altered);
for (const [id, entry] of original.seats) {
  if (!changed.seats.has(id)) continue;
  assert.equal(changed.seats.get(id).x, entry.x, `${id} moved on x`);
  assert.equal(changed.seats.get(id).z, entry.z, `${id} moved on z`);
}
const crowd = createLayout()({ projects: [project('large', ['cto'], 99, true)] });
assert.equal(crowd.seats.size, 101);
assert.equal(crowd.rooms.length, 4);
assert.equal(crowd.rooms[0].stopped, 1);
const empty = createLayout()({ projects: [project('empty', [], 0, false)] });
assert.ok(empty.quiet);
assert.equal(empty.teams.size, 0);
if (modesProof) Object.assign(fixture, performanceFixture(), {
  machine_status: { busy: true, busy_reason: 'Fixture load', on_battery: false },
});
if (figuresProof) {
  const teams = fixture.projects[0].teams;
  const sleeper = teams[0].agents.find(({ role }) => role === 'reader');
  const rest = teams.at(-1);
  rest.agents = [{ ...sleeper, id: rest.id + '/reader' }];
  rest.counts = { open: 0, in_progress: 0, done_today: 0 };
}
else if (snapshotFile) Object.assign(fixture, JSON.parse(await readFile(snapshotFile, 'utf8')));
else if (motionProof || motionReplay) {
  const source = new URL('../../../../../tests/fixtures/map-motion.json', import.meta.url);
  Object.assign(fixture, JSON.parse(await readFile(source, 'utf8')));
}

const web = fileURLToPath(new URL('../', import.meta.url));
const csp = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; font-src 'self'; connect-src 'self'; frame-ancestors 'none'";
const panel = `
export function createPanel(host, { onFocusTeam, onFlyTo }) {
  host.addEventListener('demo:focus', (event) => onFocusTeam(event.detail));
  host.addEventListener('demo:fly', (event) => onFlyTo(event.detail));
  for (const [tag, name, text] of [
    ['header', 'wm-overview', 'Wolfmux Map'],
    ['aside', 'wm-directory', 'Directory'],
  ]) {
    const node = document.createElement(tag);
    node.className = name;
    node.textContent = text;
    host.append(node);
  }
  return {
    setSnapshot() {},
    addEvents(events) { host.dataset.events = events.length; },
    select(id) { host.dataset.selected = id ?? ''; },
    setConnection(state) { host.dataset.connection = state; },
    selectTeam(id) { host.dataset.team = id; },
    inspectEvent(event) { host.dataset.inspected = event.subject; },
    setOverflow(count) { host.dataset.overflow = count; },
  };
}
`;
const mime = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript' };
function provisional(projects) {
  return projects.map((project) => ({
    ...project,
    teams: project.teams.map((team) => ({
      ...team, state: null, counts: null,
      agents: team.agents.map((agent) => ({
        ...agent, state: null, wrote_at: null, approval: null, context_percent: null,
      })),
    })),
  }));
}

let currentSnapshot = startup ? {
  at: fixture.at,
  projects: startup === 'provisional' ? provisional(fixture.projects)
    : fixture.projects.map(({ id }) => ({ id, teams: [] })),
  problems: [{ project: null, what: 'Live state is being read.' }],
  trouble: [],
} : fixture;
let events = [];
let cursor = 0;
const server = createServer(async (req, res) => {
  res.setHeader('Content-Security-Policy', csp);
  res.setHeader('X-Content-Type-Options', 'nosniff');
  const url = new URL(req.url, 'http://127.0.0.1');
  const path = url.pathname;
  if (path === '/favicon.ico') return res.writeHead(204).end();
  if (path.startsWith('/api/')) {
    res.setHeader('Content-Type', 'application/json');
    if (req.headers['x-wolfmux-map-key'] !== demoKey) return res.writeHead(403).end('{"error":"Forbidden"}');
    if (path === '/api/snapshot') res.end(JSON.stringify(currentSnapshot));
    else {
      const after = url.searchParams.get('after');
      res.end(JSON.stringify({ cursor: String(cursor), received_at: fixture.at,
        events: after === null || Number(after) === cursor ? [] : events }));
    }
    return;
  }
  const panelFile = path.match(/^\/assets\/ui\/([\w.\-]+\.(?:css|m?js))$/)?.[1];
  if (panelFiles && panelFile) {
    try {
      res.setHeader('Content-Type', mime[extname(panelFile)]);
      res.end(await readFile(join(panelFiles, panelFile)));
    } catch {
      res.writeHead(404).end();
    }
    return;
  }
  if (path === '/assets/ui/index.js' || path === '/assets/ui/panel.css') {
    const isModule = path.endsWith('.js');
    res.setHeader('Content-Type', isModule ? mime['.js'] : mime['.css']);
    res.end(isModule ? panel : `
      .wm-overview, .wm-directory {
        position: absolute;
        padding: 12px;
        box-sizing: border-box;
        background: var(--map-ui-surface);
        color: var(--map-ui-foreground);
        border: 1px solid var(--map-ui-border);
        border-radius: 6px;
        font: 650 14px system-ui, sans-serif;
      }
      .wm-overview { inset: 12px 12px auto; height: 46px; }
      .wm-directory { inset: 70px auto 12px 12px; width: 175px; }
      @media (max-width: 760px) {
        .wm-directory { display: none; }
      }
    `);
    return;
  }
  const local = path === '/' ? 'index.html' : path.match(/^\/assets\/([\w/.\-]+)$/)?.[1];
  if (!local || local.split('/').includes('..') || !mime[extname(local)]) {
    res.writeHead(404).end();
    return;
  }
  try {
    res.setHeader('Content-Type', mime[extname(local)]);
    const panelFiles = new Set(['themes/coast/panel.js', 'ui/model.mjs', 'ui/motion.mjs']);
    const base = coastPanelWeb && panelFiles.has(local) ? coastPanelWeb : web;
    const contents = await readFile(join(base, local));
    if ((heroProof || beastProof) && local === 'scene/themed-scene.js') {
      return res.end(contents.toString().replace('function draw(now) {', 'function draw(now) { window.heroDrawStart = performance.now();'));
    }
    if (modesProof && local === 'main.js') {
      return res.end(contents.toString().replace('theme, overlay: panelHost,', 'theme, overlay: panelHost, observeFrame: window.mapModeFrame,'));
    }
    res.end((motionProof || motionReplay) && local === 'main.js'
      ? contents.toString()
        .replace('theme, overlay: panelHost,', 'theme, overlay: panelHost, observeFrame: window.mapMotionSample,')
        .replace('panel.addEvents(accepted);', 'window.mapMotionLog?.push(...accepted); panel.addEvents(accepted);')
        .replace('panel.inspectEvent?.(event);', 'window.mapMotionInspections?.push(event); panel.inspectEvent?.(event);')
      : contents);
  } catch {
    res.writeHead(404).end();
  }
});

function send(count, subject, from = source, to = destination, details = {}) {
  cursor += 1;
  events = Array.from({ length: count }, (_, i) => ({
    key: `${cursor}-${i}`, at: fixture.at, kind: 'message', from,
    to, ref: `m${i}`, subject: count === 1 ? subject : `${subject} ${i}`, status: null, ...details,
  }));
}

const entry = process.env.PLAYWRIGHT;
const { chromium } = await import(entry ? pathToFileURL(resolve(entry)).href : 'playwright');
const output = process.env.MAP_SCREENSHOTS;
if (output) await mkdir(output, { recursive: true });
await new Promise((ready) => server.listen(0, '127.0.0.1', ready));

let browser;
try {
  const headedHero = heroProof && process.env.MAP_HERO_HEADED === '1';
  browser = await chromium.launch({
    headless: !headedHero,
    executablePath: process.env.CHROME_BINARY || undefined,
    args: ['--use-mock-keychain', '--password-store=basic', '--enable-unsafe-swiftshader',
      ...(headedHero ? ['--window-size=1440,900'] : []),
      ...(profile ? ['--disable-frame-rate-limit', '--disable-gpu-vsync'] : [])],
  });
  const page = await browser.newPage({
    viewport: headedHero ? null : modesProof || profile || motionProof ? { width: 1440, height: 900 } : { width: 1200, height: 820 },
    timezoneId: 'UTC',
  });
  page.setDefaultTimeout(8000);
  const errors = [];
  let eventRequests = 0;
  let detailedCasts = 0;
  const heroFiles = [];
  const beastFiles = [];
  let apiRequests = 0;
  page.on('request', (request) => {
    const {pathname: path, search} = new URL(request.url());
    if (path.startsWith('/assets/themes/coast/full/')) heroFiles.push(path);
    if (/\/full\/(?:beasts|beast-rig|beast-shapes|whale)\.js$/.test(path) ||
      path === '/assets/scene/beast-layer.js') beastFiles.push(path + search);
    if (path === '/assets/themes/coast/players.js') detailedCasts += 1;
    if (path === '/api/events') eventRequests += 1;
    if (path.startsWith('/api/')) apiRequests += 1;
  });
  page.on('pageerror', (error) => errors.push(error.message));
  page.on('console', (message) => {
    if (message.type() !== 'error') return;
    const url = message.location().url;
    const injectedFailure = beastProof && message.text().includes('net::ERR_FAILED')
      && (url.endsWith('/assets/scene/beast-layer.js') || url.endsWith('/assets/themes/coast/full/beasts.js'));
    if (!injectedFailure) errors.push(`${message.text()} ${url}`);
  });
  await page.addInitScript(() => {
    window.mapFrames = 0;
    window.mapInstancedDraws = 0;
    window.mapDraws = 0;
    window.mapLastDraws = 0;
    window.mapSamples = [];
    window.mapProfile = false;
    const pixel = new Uint8Array(4);
    let drawContext = null;
    const frame = window.requestAnimationFrame;
    window.requestAnimationFrame = (callback) => frame((time) => {
      window.mapFrames += 1;
      window.mapLastDraws = window.mapDraws || window.mapLastDraws;
      window.mapDraws = 0;
      drawContext = null;
      const start = performance.now();
      callback(time);
      if (window.mapProfile && drawContext) {
        document.querySelector('.wm-map-labels')?.getBoundingClientRect();
        document.querySelector('#panel')?.getBoundingClientRect();
        const submitted = performance.now();
        const gl = drawContext;
        gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
        const end = performance.now();
        window.mapSamples.push({
          at: start, total: end - start, scriptAndLayout: submitted - start,
          gpuWait: end - submitted, draws: window.mapDraws,
        });
      }
    });
    const methods = ['drawElementsInstanced', 'drawArraysInstanced', 'drawElements', 'drawArrays'];
    for (const method of methods) {
      const draw = WebGL2RenderingContext.prototype[method];
      WebGL2RenderingContext.prototype[method] = function (...args) {
        if (method.endsWith('Instanced')) window.mapInstancedDraws += 1;
        window.mapDraws += 1;
        if (window.mapProfile) drawContext = this;
        return draw.apply(this, args);
      };
    }
  });

  if (modesProof) await page.addInitScript((figures) => {
    window.modeStats = { count: 0, last: null, peak: null };
    window.mapModeFrame = ({ renderer, agents, effects, world, heroes, camera, now }) => {
      const { render, memory } = renderer.info;
      const sample = {
        calls: render.calls, triangles: render.triangles, textures: memory.textures, geometries: memory.geometries,
        span: camera.viewSize(), moving: camera.moving(),
        heroes: heroes.filter(({ variant }) => variant !== 'compact')
          .map((hero) => ({ ...hero, pick: camera.screen(world.agent(hero.id).object.position) })),
        compactHeroes: heroes.filter(({ variant }) => variant === 'compact'),
        agents: agents.size, effects: effects.size, dpr: renderer.getPixelRatio(),
        animals: ['dragonFire', 'whaleDance', 'lionRoar'].filter((move) => typeof world.moves?.[move] === 'function'),
        shadows: renderer.shadowMap.enabled, mode: document.querySelector('#scene').dataset.renderMode,
      };
      if (figures) {
        const project = (entity) => entity?.object && camera.screen(entity.object.getWorldPosition(entity.object.position.clone()));
        window.figureSample = {
          mode: sample.mode, moving: camera.moving(), span: camera.viewSize(),
          signals: (world.signals ?? []).filter((signal) => signal.visible()).map((signal) => ({
            title: signal.title, point: project(signal), lift: signal.figure?.position.y,
            fallback: signal.fallback?.visible,
          })),
          agents: [...agents].map(([id, member]) => {
            const entity = world.agent(id);
            const body = entity?.figure?.getWorldPosition(entity.figure.position.clone());
            if (body) body.y += .62;
            return {
              id, role: member.agent.role, state: member.state, point: project(entity),
              lowPoint: body && camera.screen(body),
            };
          }),
          human: project(world.human()), heroes, beasts: world.visibleBeasts?.() ?? [],
        };
      }
      if (window.zoomTiming) window.zoomTiming.push([now, performance.now() - window.heroDrawStart]);
      if (window.modeStats.timing) window.modeStats.timing.push([now, performance.now() - window.heroDrawStart]);
      window.modeStats.count++;
      window.modeStats.last = sample;
      if (window.modeStats.peak && sample.effects >= 1) {
        for (const key of ['calls', 'triangles', 'textures']) {
          window.modeStats.peak[key] = Math.max(window.modeStats.peak[key] ?? 0, sample[key]);
        }
      }
    };
  }, figuresProof || beastProof);
  if (motionProof) await page.addInitScript(installMotionCapture, motionCaptureOptions);
  if (motionReplay) await page.addInitScript(() => {
    window.mapMotionLog = [];
    window.mapMotionInspections = [];
    const capture = window.mapMotionSample;
    window.mapMotionSample = (sample) => {
      capture?.(sample);
      window.mapLetterTargets = [];
      for (const { effect, event } of sample.effects) {
        if (!effect.letter || !effect.entity?.object) continue;
        const object = effect.entity.object;
        const worldPoint = object.getWorldPosition(object.position.clone());
        window.mapLetterTargets.push({ title: event.title, point: sample.camera.screen(worldPoint) });
      }
    };
  });

  if (heroProof || beastProof) await page.addInitScript(() => {
    if (sessionStorage.getItem('hero-proof-started')) return;
    localStorage.setItem('wolfmux-map-detail', 'light');
    sessionStorage.setItem('hero-proof-started', '1');
  });
  const address = `http://127.0.0.1:${server.address().port}/${archipelago ? '?theme=archipelago' : islands ? '?theme=islands' : '?theme=placeholder'}`;
  await page.goto(`${address}#key=${demoKey}`);
  try {
    await page.waitForFunction((coast) => coast ? window.mapLastDraws > 0 : window.mapInstancedDraws > 0,
      archipelago, { timeout: 12000 });
  } catch (error) {
    throw new Error(`Map never rendered: ${errors.join('; ')} ${await page.locator('body').innerText()}`, { cause: error });
  }
  await waitForPanel(page);
  if (beastProof) {
    await verifyBeasts(page, { output, beastFiles });
  } else if (figuresProof) {
    await verifyFigures(page, output);
  } else if (heroProof) {
    await verifyHeroes(page, {
      output, heroFiles, quick: process.env.MAP_HERO_QUICK === '1',
      omitAgent: (role) => {
        currentSnapshot = structuredClone(fixture);
        const team = currentSnapshot.projects[0].teams[0];
        team.agents = team.agents.filter((agent) => agent.role !== role);
      },
      expandRoster: () => {
        currentSnapshot = structuredClone(fixture);
        const team = currentSnapshot.projects[0].teams.at(-1);
        team.agents.push({ ...team.agents[0], id: team.id + '/overflow', role: 'crew', kind: 'worker' });
      },
      restoreSnapshot: () => { currentSnapshot = fixture; },
    });
    await verifyCompactFinish(page);
  } else if (modesProof) {
    await verifyModes(page, {
      output, detailedCasts: () => detailedCasts,
      fly: () => send(6, 'Fixture flight', 'fixture/harbor/lead', 'fixture/atlas/builder'),
      setStatus: (value) => { currentSnapshot = { ...fixture, machine_status: value }; },
    });
  } else if (motionProof || motionReplay) {
    if (motionProof) await verifyMotion(page, output);
    if (motionReplay) await checkMotionReplay(page);
    await verifyHidden(page, () => apiRequests);
  } else if (profile) {
    await profileFrames(page);
  } else if (startup) {
    if (startup === 'provisional') await checkProvisional(page);
    else await checkStartup(page);
  } else if (archipelago) {
    await checkArchipelago(page);
  } else if (panelFiles) {
    await checkRealPanel(page);
  } else if (islands) {
    await checkIslands(page);
  } else {
    const labels = page.locator('.wm-map-label');
    assert.equal(await page.locator('.wm-map-agent').count(), 101);
    const unavailableLabels = await page.locator('.wm-map-agent:not(.wm-map-stopped)').evaluateAll((items) =>
      items.filter((item) => getComputedStyle(item).visibility !== 'visible').map(({ textContent }) => textContent));
    assert.deepEqual(unavailableLabels, [], 'Every running agent has space for a label on desktop');
    const quiet = page.getByText('Quiet area · 1 project', { exact: true });
    assert.ok(await quiet.isVisible());
    assert.ok((await quiet.boundingBox()).x > 187, 'The quiet area clears the directory');
    const collisions = await labels.evaluateAll((items) => {
      const visible = items.filter((item) => getComputedStyle(item).visibility === 'visible');
      const boxes = visible.map((item) => item.getBoundingClientRect());
      return boxes.some((a, i) => boxes.slice(i + 1).some((b) =>
        a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top));
    });
    assert.equal(collisions, false);
    if (output) await page.screenshot({ path: join(output, 'map-overview.png') });

    const pick = page.getByText('◆ build', { exact: true });
    assert.equal(await pick.count(), 1);
    const box = await pick.boundingBox();
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
    assert.equal(await page.locator('#panel').getAttribute('data-selected'), destination);
    const beforePan = await pick.boundingBox();
    await page.mouse.move(600, 700);
    await page.mouse.down();
    await page.mouse.move(680, 740, { steps: 6 });
    await page.mouse.up();
    const afterPan = await pick.boundingBox();
    assert.ok(afterPan.x - beforePan.x > 40);
    await page.mouse.wheel(0, -100);
    await page.keyboard.down('Shift');
    await page.mouse.move(600, 700);
    await page.mouse.down();
    await page.mouse.move(640, 700, { steps: 6 });
    await page.mouse.up();
    await page.keyboard.up('Shift');

    await page.waitForTimeout(100);
    const idleFrames = await page.evaluate(() => window.mapFrames);
    await page.waitForTimeout(300);
    assert.equal(await page.evaluate(() => window.mapFrames), idleFrames);
    send(1, 'Review is ready');
    const eventLabel = page.getByText('release/lead > atlas/build: Review is ready', { exact: true });
    await eventLabel.waitFor();
    if (output) await page.screenshot({ path: join(output, 'map-courier.png') });
    const fps = await page.evaluate(async () => {
      const before = window.mapFrames;
      await new Promise((ready) => setTimeout(ready, 500));
      return (window.mapFrames - before) * 2;
    });
    assert.ok(fps >= 30, `Slow courier animation: about ${fps} frames/s`);
    console.log(`Courier animation during smoke: about ${fps} frames/s`);

    async function focus(id) {
      await page.locator('#panel').evaluate((host, id) => {
        host.dispatchEvent(new CustomEvent('demo:focus', { detail: id }));
      }, id);
      await page.waitForTimeout(100);
    }

    await focus('demo/atlas');
    const room = await page.getByText('atlas', { exact: true }).boundingBox();
    assert.ok(Math.abs(room.x + room.width / 2 - 700) < 190);
    await focus(null);

    send(1, 'Within the team', 'demo/atlas/build', 'demo/atlas/ops');
    const localCourier = page.getByText('atlas/build > atlas/ops: Within the team', { exact: true });
    await localCourier.waitFor();
    await page.waitForTimeout(1000);
    if (output) await page.screenshot({ path: join(output, 'map-local.png') });
    await page.waitForTimeout(1000);
    assert.ok(await localCourier.isVisible(), 'A short in-team trip stays visible');

    await page.emulateMedia({ reducedMotion: 'reduce' });
    send(200, 'Queued event');
    await page.waitForFunction(() => document.querySelector('#panel').dataset.events === '200');
    await page.getByText('Queued event', { exact: false }).first().waitFor();
    assert.ok(await page.locator('.wm-map-event').count() <= 3);

    await page.evaluate(() => {
      Object.defineProperty(document, 'hidden', { configurable: true, value: true });
      document.dispatchEvent(new Event('visibilitychange'));
    });
    const hiddenFrames = await page.evaluate(() => window.mapFrames);
    const hiddenRequests = eventRequests;
    await page.waitForTimeout(1200);
    assert.equal(await page.evaluate(() => window.mapFrames), hiddenFrames);
    assert.equal(eventRequests, hiddenRequests);
    await page.evaluate(() => {
      delete document.hidden;
      document.dispatchEvent(new Event('visibilitychange'));
    });
    await page.waitForFunction((previous) => window.mapFrames > previous, hiddenFrames);

    await page.setViewportSize({ width: 450, height: 740 });
    if (output) await page.screenshot({ path: join(output, 'map-narrow.png') });
    const reducedDraws = await page.evaluate(() => window.mapFrames);
    await page.waitForTimeout(230);
    assert.ok((await page.evaluate(() => window.mapFrames)) - reducedDraws < 5);
    console.log('Map smoke passed: 100 agents, instanced draws, label placement, selection, pan, zoom, rotation, team focus, idle and hidden rendering, polling, courier, reduced motion, burst.');
  }
  assert.equal(page.url(), address);
  await page.reload();
  await waitForPanel(page);
  assert.deepEqual(errors, []);
  const invalid = await browser.newPage();
  let deniedRequests = 0;
  invalid.on('request', (request) => {
    if (new URL(request.url()).pathname.startsWith('/api/')) deniedRequests += 1;
  });
  await invalid.goto(address);
  await invalid.getByText('This page has no valid key. Run teamctl map again.').waitFor();
  const requestsBeforeWait = deniedRequests;
  await invalid.waitForTimeout(1200);
  assert.equal(deniedRequests, requestsBeforeWait);
  console.log('Map key smoke passed: fragment removed, stored key survives reload, 403 stops polling.');
} finally {
  await browser?.close();
  server.close();
}

async function checkIslands(page) {
  assert.equal(await page.locator('.wm-map-agent').count(), 95);
  if (output) await page.screenshot({ path: join(output, 'islands-overview.png') });
  await page.locator('.wm-map-label:visible').filter({ hasText: /You/ }).first().waitFor();
  assert.equal(await page.locator('.wm-map-agent:visible').filter({ hasText: /^build$/ }).count(), 0);

  const firstFrame = await page.evaluate(() => window.mapFrames);
  await page.waitForTimeout(800);
  const stats = await page.evaluate((before) => ({
    fps: Math.round((window.mapFrames - before) / 0.8),
    draws: window.mapLastDraws,
  }), firstFrame);
  assert.ok(stats.draws > 0 && stats.draws <= 600, `${stats.draws} draw calls exceeded budget`);
  assert.ok(stats.fps >= 30, `Slow islands animation: ${stats.fps} frames/s`);
  console.log(`Islands 45 running + 49 stopped: ${stats.fps} frames/s, ${stats.draws} draw calls`);

  await page.locator('.wm-map-room').filter({ hasText: /^orchard/ }).click({ force: true });
  assert.equal(await page.locator('#panel').getAttribute('data-team'), 'demo/orchard');
  await page.locator('#panel').evaluate((host) => {
    host.dispatchEvent(new CustomEvent('demo:fly', { detail: { agent: 'demo/atlas/build' } }));
  });
  await page.locator('.wm-map-task-sign:visible').filter({ hasText: /Review the atlas handoff/ }).first().waitFor();
  assert.equal(await page.locator('#panel').getAttribute('data-selected'), 'demo/atlas/build');
  if (output) await page.screenshot({ path: join(output, 'islands-near.png') });

  await page.locator('#panel').evaluate((host) => {
    host.dispatchEvent(new CustomEvent('demo:focus', { detail: null }));
  });
  send(1, 'Island route check');
  const event = page.getByText(/release\/lead > atlas\/build: Island route check/);
  await event.waitFor();
  await event.click({ force: true });
  assert.equal(await page.locator('#panel').getAttribute('data-inspected'), 'Island route check');
  if (output) await page.screenshot({ path: join(output, 'islands-courier.png') });

  send(1, 'Station handoff', 'demo/atlas/lead', 'demo/atlas/build', { kind: 'task_assigned' });
  await page.locator('.wm-map-event:visible').filter({ hasText: /Station handoff/ }).waitFor();
  send(1, 'Ready for review', 'demo/atlas/build', 'demo/atlas/build', { kind: 'task_status', status: 'review' });
  await page.locator('.wm-map-event:visible').filter({ hasText: /atlas\/build > atlas\/lead: Ready for review/ }).waitFor();
  send(1, 'Closed item', 'demo/atlas/build', 'demo/atlas/build', {
    kind: 'task_status', status: 'closed', at: new Date(Date.parse(fixture.at) + 5000).toISOString(),
  });
  await page.waitForTimeout(1100);
  await page.emulateMedia({ reducedMotion: 'reduce' });
  send(200, 'Burst event');
  await page.waitForFunction(() => Number(document.querySelector('#panel').dataset.overflow) >= 174);
  assert.ok(await page.locator('.wm-map-event').count() <= 6);
  console.log('Islands browser smoke passed: overview, near task signs, fly-to, team selection, inspect courier, reduced motion and overflow.');
}

async function waitForPanel(page) {
  await page.waitForFunction(({ real, coast }) => {
    if (coast) return document.querySelector('.bay-ui .bay-brand')?.textContent.includes(' running');
    return real ? document.querySelector('.wm-connection')?.dataset.state === 'live'
      : document.querySelector('#panel').dataset.connection === 'live';
  }, { real: Boolean(panelFiles), coast: archipelago });
}

async function checkRealPanel(page) {
  assert.match(await page.locator('dl.wm-totals').innerText(), /45/);
  if (output) await page.screenshot({ path: join(output, 'islands-panel.png') });

  await page.getByRole('button', { name: 'Directory', exact: true }).click();
  await page.locator('[data-agent="demo/atlas/build"]').click();
  assert.match(await page.locator('.wm-detail').innerText(), /build/i);
  const close = page.getByRole('button', { name: 'Close directory' });
  if (await close.isVisible()) await close.click();
  await page.getByRole('button', { name: /What needs me/ }).click();
  assert.ok(await page.locator('.wm-need-current').isVisible());
  await page.locator('.wm-map-task-sign:visible').filter({ hasText: /Write the studio handoff/ }).first().waitFor();
  if (output) await page.screenshot({ path: join(output, 'islands-panel-focus.png') });

  await page.reload();
  await waitForPanel(page);
  await page.emulateMedia({ reducedMotion: 'reduce' });
  send(1, 'Courier inspection');
  const event = page.locator('.wm-map-event').filter({ hasText: /Courier inspection/ });
  await event.click();
  assert.match(await page.locator('.wm-detail').innerText(), /Courier inspection/);
  console.log('Integrated panel passed: snapshot totals, directory selection, needs tour, courier details.');
}

async function checkStartup(page) {
  const status = page.getByText('Reading teams...', { exact: true });
  assert.ok(await status.isVisible());
  assert.equal(await page.locator('.wm-map-room').count(), 1);
  assert.equal(await page.locator('.wm-map-problem, .wm-map-board, .wm-map-agent').count(), 0);
  if (output) await page.screenshot({ path: join(output, 'islands-reading-teams.png') });

  currentSnapshot = fixture;
  await page.locator('.wm-map-room:visible').filter({ hasText: /^orchard/ }).waitFor({ timeout: 12_500 });
  assert.equal(await status.count(), 0);
  assert.equal(await page.locator('.wm-map-room').count(), fixture.projects[0].teams.length + 1);
  if (output) await page.screenshot({ path: join(output, 'islands-first-sample.png') });
  console.log('Startup passed: neutral harbour-only view expands after the first team sample.');
}

async function checkProvisional(page) {
  const pending = page.locator('.wm-map-room').filter({ hasText: /cto · live state not known/i });
  assert.ok(await pending.isVisible());
  assert.equal(await page.locator('.wm-map-agent').count(), 99);
  assert.equal(await page.locator('.wm-map-stopped').count(), 0);
  const before = await page.evaluate(() => window.mapFrames);
  await page.waitForTimeout(420);
  assert.equal(await page.evaluate(() => window.mapFrames), before, 'Provisional people stay still');
  if (output) await page.screenshot({ path: join(output, 'islands-provisional.png') });

  currentSnapshot = fixture;
  await page.locator('.wm-map-room:visible').filter({ hasText: /^cto · .* working/ }).waitFor({ timeout: 12_500 });
  assert.equal(await pending.count(), 0);
  assert.ok(await page.locator('.wm-map-stopped').count() > 0);
  console.log('Provisional startup passed: static unknown agents become live or stopped without a reload.');
}

async function checkArchipelago(page) {
  const atlas = page.locator('.bay-label.bay-team').filter({ hasText: /^atlas/ });
  await atlas.waitFor();
  if (output) await page.screenshot({ path: join(output, 'archipelago-machine.png') });

  const start = await page.evaluate(() => window.mapFrames);
  await page.waitForTimeout(1000);
  const perf = await page.evaluate((before) => ({
    fps: window.mapFrames - before, draws: window.mapLastDraws,
  }), start);
  console.log(`Archipelago, 94 agents: ${perf.fps} frames/s, ${perf.draws} draw calls`);
  assert.ok(perf.fps > 0 && perf.draws > 0);

  await atlas.click();
  const role = page.locator('.bay-label.bay-agent:visible').filter({ hasText: /^build/ });
  await role.waitFor();
  await page.waitForTimeout(720);
  if (output) await page.screenshot({ path: join(output, 'archipelago-team.png') });
  const roleBox = await role.boundingBox();
  assert.ok(roleBox.x + roleBox.width < 840, 'Team labels clear the right panel rail');
  assert.ok(await page.locator('.bay-drawer').isVisible());
  await page.mouse.click(roleBox.x + roleBox.width / 2, roleBox.y + roleBox.height + 21);
  await page.waitForTimeout(720);
  const drawer = page.locator('.bay-drawer');
  await drawer.getByRole('heading', { name: 'build', exact: true }).waitFor();
  const focused = page.locator('.bay-label.bay-agent:visible').filter({ hasText: /^build/ });
  const contrast = await focused.evaluate((label) => {
    function luminance(color) {
      const channels = color.match(/\d+(?:\.\d+)?/g).slice(0, 3).map((channel) => {
        const value = Number(channel) / 255;
        return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
      });
      return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722;
    }
    const background = luminance(getComputedStyle(label).backgroundColor);
    const foreground = luminance(getComputedStyle(label.querySelector('span')).color);
    return (Math.max(background, foreground) + 0.05) / (Math.min(background, foreground) + 0.05);
  });
  assert.ok(contrast >= 4.5, `Yellow label detail contrast was ${contrast.toFixed(2)}:1`);
  console.log(`Yellow agent label detail contrast: ${contrast.toFixed(2)}:1`);
  if (output) await page.screenshot({ path: join(output, 'archipelago-agent.png') });

  await page.mouse.move(1175, 795);
  const nameBox = await focused.locator('strong').boundingBox();
  await focused.evaluate((node) => { window.focusedBeforeRefresh = node; });
  currentSnapshot = structuredClone(fixture);
  const updated = currentSnapshot.projects[0].teams.find(({ name }) => name === 'atlas')
    .agents.find(({ id }) => id === destination);
  updated.tasks[0].status = 'in_progress';
  updated.wrote_at = currentSnapshot.at;
  currentSnapshot.trouble = currentSnapshot.trouble.filter(({ agent }) => agent !== destination);
  const refreshed = page.locator('.bay-label.bay-agent:visible[data-activity="working"]').filter({ hasText: /^build/ });
  await refreshed.waitFor({ timeout: 12_500 });
  assert.ok(await refreshed.evaluate((node) => node === window.focusedBeforeRefresh), 'The selected label stays mounted');
  const afterBox = await refreshed.locator('strong').boundingBox();
  const centerShift = (afterBox.x + afterBox.width / 2) - (nameBox.x + nameBox.width / 2);
  assert.ok(Math.abs(centerShift) < 2 && Math.abs(afterBox.y - nameBox.y) < 2,
    'The label stays on the same anchor during refresh');

  await page.getByRole('button', { name: 'Back to team' }).click();
  await page.waitForTimeout(720);
  const repick = await refreshed.boundingBox();
  await page.mouse.click(repick.x + repick.width / 2, repick.y + repick.height + 21);
  await drawer.getByRole('heading', { name: 'build', exact: true }).waitFor();
  console.log('Archipelago state-change smoke passed: the label and offset picking still target the same agent.');

  await page.getByRole('button', { name: 'Whole machine' }).first().click();
  await atlas.waitFor();
  await page.waitForTimeout(720);
  send(1, 'A Coast handoff');
  const event = page.locator('.wm-event-tag').filter({ hasText: /A Coast handoff/ });
  await event.waitFor();
  if (output) await page.screenshot({ path: join(output, 'archipelago-event.png') });
  await event.press('Enter');
  await page.locator('.bay-drawer').getByText('A Coast handoff', { exact: true }).waitFor();
  console.log('Archipelago browser smoke passed: opted-in panel, world labels, detail rail and courier details.');
}

async function profileFrames(page) {
  const roster = fixture.projects.flatMap(({ teams }) => teams).flatMap(({ agents }) => agents);
  const running = roster.filter(({ state }) => state === 'running');
  const theme = archipelago ? 'archipelago' : 'islands';
  if (!archipelago && running.length) {
    send(1, 'Profile frame', running[0].id, running.at(-1).id);
    await page.locator('.wm-map-event').filter({ hasText: 'Profile frame' }).waitFor();
  }
  await page.evaluate(() => {
    window.mapSamples.length = 0;
    window.mapProfile = true;
  });
  await page.waitForTimeout(1000);
  const samples = await page.evaluate(() => {
    window.mapProfile = false;
    return window.mapSamples;
  });
  assert.ok(samples.length >= 30, `Too few rendered frames sampled: ${samples.length}`);
  const p95 = (values) => {
    values.sort((a, b) => a - b);
    return values[Math.ceil(values.length * 0.95) - 1].toFixed(2);
  };
  const stat = (field) => p95(samples.map((sample) => sample[field]));
  const intervals = samples.slice(1).map(({ at }, index) => at - samples[index].at);
  console.log(`${theme}: ${running.length} running / ${roster.length} recorded; ${samples.length} samples at 1440×900`);
  console.log(`p95 full callback + GPU synchronization ${stat('total')} ms, script + DOM layout ${stat('scriptAndLayout')} ms, GPU wait ${stat('gpuWait')} ms, between rendered frames ${p95(intervals)} ms, draw calls ${stat('draws')}`);
  if (output) await page.screenshot({ path: join(output, `${theme}-frame-profile.png`) });
}

async function checkMotionReplay(page) {
  const replay = page.getByText(/^Replay · \d{2}:\d{2}$/);
  await replay.waitFor({ timeout: 23_000 });
  assert.equal(await page.evaluate(() => window.mapMotionLog.length), 0, 'Replay does not re-log recent events');
  assert.ok(await page.locator('.wm-event-tag:visible').count() <= 3);
  if (output) await page.screenshot({ path: join(output, 'motion-replay.png') });

  const { agents } = fixture.projects[0].teams.find((team) => team.agents.length >= 2);
  const from = agents[0];
  const to = agents[1];
  const title = 'An invented test dispatch';
  send(1, title, from.id, to.id, { what: 'message', title });
  const tag = page.locator('.wm-event-tag:visible').filter({ hasText: title });
  await tag.waitFor();
  assert.equal(await replay.isVisible(), false);
  assert.equal(await tag.locator('strong').innerText(), `${from.role} → ${to.role}`);
  assert.equal(await page.evaluate(() => window.mapMotionLog.length), 1);
  assert.ok(await page.locator('.wm-event-tag:visible').count() <= 3);
  await page.waitForFunction((name) => window.mapLetterTargets.some((entry) => entry.title === name), title);
  const { point } = await page.evaluate((name) => window.mapLetterTargets.find((entry) => entry.title === name), title);
  await page.mouse.click(point.x, point.y);
  await page.locator('.bay-drawer').getByText(title, { exact: true }).waitFor();
  assert.equal(await page.evaluate(() => window.mapMotionInspections.length), 1);
  await tag.press('Enter');
  assert.equal(await page.evaluate(() => window.mapMotionInspections.length), 2);
  if (output) await page.screenshot({ path: join(output, 'motion-letter.png') });

  await page.emulateMedia({ reducedMotion: 'reduce' });
  const quietTitle = 'An invented dispatch during reduced motion';
  send(1, quietTitle, from.id, to.id, { what: 'message', title: quietTitle });
  await page.waitForFunction((name) => window.mapMotionLog.some((event) => event.title === name), quietTitle);
  assert.equal(await page.locator('.wm-event-tag:visible').count(), 0);
  assert.equal(await replay.isVisible(), false);
  console.log('Motion replay: quiet replay, live preemption, same-team names, letter and tag inspection, and reduced-motion log passed.');
}
