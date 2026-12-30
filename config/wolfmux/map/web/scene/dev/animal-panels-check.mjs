// Independent positive motion proof, then live panel checks, against the real Map bundle.
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdir, readFile } from 'node:fs/promises';
import { extname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const web = fileURLToPath(new URL('../../', import.meta.url));
const { chromium } = await import(process.env.PLAYWRIGHT
  ? pathToFileURL(resolve(process.env.PLAYWRIGHT)).href : 'playwright');
const output = process.env.MAP_SCREENSHOTS;
if (output) await mkdir(output, { recursive: true });
const motionOnly = process.env.MAP_ANIMAL_MOTION_ONLY === '1';
const only = process.env.MAP_ANIMAL_ONLY;
const problems = [];
const stamp = () => new Date().toISOString();
const cto = 'fixture/cto';
const dock = 'fixture/dock';
const teams = [[cto, 'cto'], [dock, 'Harbor team']].map(([id, name]) => ({
  id, name, state: 'running', is_hub: id === cto,
  counts: { open: 1, in_progress: 1, blocked: 0, review: 0, done_today: 0 },
  agents: [{ id: id + '/lead', role: 'lead', kind: 'lead', state: 'running', tasks: [],
    doing: { kind: 'waiting', text: 'At the dock', at: stamp() } }],
}));
let snapshot = { at: stamp(), stale_seconds: 0, problems: [], trouble: [], blocked: [], recent_events: [],
  machine_status: { busy: true, busy_reason: 'Fixture load', on_battery: false },
  projects: [{ id: 'fixture', teams, human_ask_count: 0 }] };
const events = [];
const mime = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css' };
const server = createServer(async (request, response) => {
  const url = new URL(request.url, 'http://127.0.0.1');
  function json(value) {
    response.writeHead(200, { 'Content-Type': 'application/json' });
    response.end(JSON.stringify(value));
  }
  if (url.pathname === '/api/snapshot') {
    if (!snapshot.stale_seconds && Date.now() - Date.parse(snapshot.at) > 8_000) snapshot = { ...snapshot, at: stamp() };
    return json(snapshot);
  }
  if (url.pathname === '/api/events') return json({ events: events.slice(Number(url.searchParams.get('after') ?? events.length)),
    cursor: String(events.length), received_at: stamp() });
  if (url.pathname === '/api/asks') return json({ asks: [], unread: [], more: false });
  if (url.pathname === '/api/coming') return json({ items: [] });
  if (url.pathname === '/api/commands') return json({ waiting: null, recent: [] });
  const local = url.pathname === '/' ? 'index.html' : url.pathname.match(/^\/assets\/([\w./-]+)$/)?.[1];
  if (!local || local.split('/').includes('..')) return response.writeHead(404).end();
  try {
    let file = await readFile(join(web, local));
    if (local === 'main.js') file = file.toString()
      .replace('theme, overlay: panelHost,', 'theme, overlay: panelHost, observeFrame: window.captureAnimalFrame,')
      .replace('scene.setSnapshot(snapshot);', 'scene.setSnapshot(snapshot); window.animalSnapshot = snapshot;')
      .replace('const displayMode =', 'window.readAnimalActivity = scene.getAnimalActivity; const displayMode =');
    response.writeHead(200, { 'Content-Type': mime[extname(local)] ?? 'application/octet-stream' });
    response.end(file);
  } catch {
    response.writeHead(404).end();
  }
});
await new Promise((ready) => server.listen(0, '127.0.0.1', ready));
let browser;
try {
  browser = await chromium.launch({ executablePath: process.env.CHROME_BINARY || undefined, headless: true,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'] });
  const page = await browser.newPage({ viewport: { width: 1150, height: 760 }, reducedMotion: 'no-preference' });
  await page.addInitScript(() => {
    window.captureAnimalFrame = ({ world }) => {
      window.animalPose = Object.fromEntries((world.signals ?? []).map(({ id, motion }) => [id, { ...motion }]));
    };
  });
  const address = 'http://127.0.0.1:' + server.address().port + '/?theme=archipelago#key=fixture';
  let opened = false;
  async function openMap() {
    snapshot = { ...snapshot, at: stamp() };
    if (opened) await page.reload();
    else {
      await page.goto(address);
      opened = true;
    }
    await page.waitForFunction(() => window.animalPose?.dragon && document.body.innerText.includes('Messages live'),
      null, { timeout: 20_000 });
  }
  await openMap();
  const meanings = {
    Dragon: 'Flies to a team that is blocked or waits for you, and breathes fire there until it is solved.',
    Whale: 'Dances when a task is accepted.',
    Lion: 'Roars when the CTO lead sends a task or message.',
  };
  async function inspect(title) {
    await page.getByRole('button', { name: 'Find teams and agents' }).evaluate((button) => button.click());
    await page.getByRole('region', { name: 'Directory' }).getByRole('button', { name: title, exact: true })
      .evaluate((button) => button.click());
    return page.getByRole('region', { name: title, exact: true });
  }
  async function check(panel, title, ...words) {
    if (motionOnly) return;
    try {
      const text = (await panel.textContent()).replace(/\s+/g, ' ');
      assert.ok(!text.includes('Decoration for now'), 'legacy copy is visible');
      for (const want of ['What it means', meanings[title], 'Right now', ...words]) {
        assert.ok(text.includes(want), 'missing ' + want);
      }
    } catch (error) {
      problems.push(new Error(title + ' panel expected ' + words.join(' / '), { cause: error }));
      console.log(title + ' panel failed for ' + words.join(' / ') + ' (' + error.message + ')');
    }
  }
  async function active(animal, title, subject, team, panel) {
    await page.waitForFunction(([name, currentSubject, verifyPose]) => {
      if (window.readAnimalActivity(name)?.subject !== currentSubject) return false;
      if (!verifyPose) return true;
      if (name === 'dragon') return window.animalPose.dragon.breath > .1;
      if (name === 'whale') return window.animalPose.whale.dance > .08;
      return window.animalPose.lion.roar > .1;
    }, [animal, subject, motionOnly], { timeout: 120_000 }).catch(async (error) => {
      const state = await page.evaluate((name) => ({ activity: window.readAnimalActivity?.(name), pose: window.animalPose?.[name],
        blocked: window.animalSnapshot?.blocked, trouble: window.animalSnapshot?.trouble }), animal);
      throw new Error(title + ' did not reach the expected pose for ' + subject + ' ' + JSON.stringify(state), { cause: error });
    });
    const pose = await page.evaluate((name) => window.animalPose[name], animal);
    console.log(title + ' activity for ' + subject + ' with pose ' + JSON.stringify(pose));
    if (!motionOnly) await panel.getByText(subject, { exact: false }).first().waitFor({ timeout: 4_000 }).catch(() => {});
    await check(panel, title, subject, team);
    if (!motionOnly && output) await page.screenshot({ path: join(output, animal + '-right-now.png') });
  }
  async function idle(animal, title, panel) {
    await page.waitForFunction((name) => window.readAnimalActivity(name) === null, animal, { timeout: 20_000 });
    if (!motionOnly) {
      await panel.getByText('Nothing right now.', { exact: true }).waitFor({ timeout: 15_000 }).catch(() => {});
      await check(panel, title, 'Nothing right now.');
    }
  }
  for (const [animal, title, kind, from, to, id, subject, name] of [
    ['whale', 'Whale', 'task_accepted', dock + '/lead', dock + '/lead', 't12', 'Finish the chart', 'Harbor team'],
    ['lion', 'Lion', 'message', cto + '/lead', dock + '/lead', 'm51', 'Read the field notes', 'cto'],
  ].filter(([animal]) => !only || only === animal)) {
    const panel = motionOnly ? null : await inspect(title);
    await idle(animal, title, panel);
    events.push({ key: 'fixture/event/' + id, kind, at: stamp(), from, to,
      task: kind === 'task_accepted' ? id : null, ref: id, subject, title: subject, what: 'message' });
    await active(animal, title, subject, name, panel);
    await openMap();
  }
  if (!only || only === 'dragon') {
    const dragon = motionOnly ? null : await inspect('Dragon');
    await idle('dragon', 'Dragon', dragon);
    const now = stamp();
    snapshot = { ...snapshot, at: now, blocked: [{ team: dock, agent: dock + '/lead', since: now,
      project: 'fixture', task: 't17', title: 'Repair the dock gate' }],
    trouble: [{ kind: 'blocked', team: dock, agent: dock + '/lead', since: now, text: 'Repair the dock gate' }] };
    await active('dragon', 'Dragon', 'Repair the dock gate', 'Harbor team', dragon);
    snapshot = { ...snapshot, at: stamp(), blocked: [], trouble: [{ kind: 'human_ask', team: dock, id: 'm62',
      subject: 'Which lantern?', since: stamp() }],
    projects: snapshot.projects.map((project) => ({ ...project, human_ask_count: 1 })) };
    await active('dragon', 'Dragon', 'Which lantern?', 'Harbor team', dragon);
    snapshot = { ...snapshot, at: stamp(), trouble: [],
      projects: snapshot.projects.map((project) => ({ ...project, human_ask_count: 0 })) };
    await idle('dragon', 'Dragon', dragon);
    if (!motionOnly) {
      const checkRest = async (message) => {
        try {
          await dragon.getByText(message, { exact: true }).waitFor({ timeout: 15_000 });
          assert.equal(await dragon.getByText('Nothing right now.', { exact: true }).count(), 0);
        } catch (error) { problems.push(error); }
      };
      snapshot = { ...snapshot, at: new Date(Date.now() - 180_000).toISOString(), stale_seconds: 180 };
      await checkRest('The dragon rests until the map is current.');
      snapshot = { ...snapshot, at: stamp(), stale_seconds: 0 };
      await idle('dragon', 'Dragon', dragon);
      await page.emulateMedia({ reducedMotion: 'reduce' });
      await checkRest('The dragon rests with reduced motion.');
    }
  }
  if (problems.length) throw new AggregateError(problems, 'Animal panel checks');
} finally {
  await browser?.close();
  await new Promise((done) => server.close(done));
}
