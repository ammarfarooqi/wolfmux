// Test a joined web directory with the opt-in Coast panel and a fake HTTP API.
// Usage: node coast-check.cjs WEB_DIR SCREENSHOTS [CAPTURED_SNAPSHOT_JSON]
// Run only the captured-data screenshots by setting COAST_CAPTURE_ONLY=1.
const assert = require('node:assert/strict');
const { readFile, mkdir } = require('node:fs/promises');
const { extname, join, resolve, sep } = require('node:path');
const { chromium } = require('playwright');

const web = resolve(process.argv[2]);
const output = resolve(process.argv[3]);
const capture = process.argv[4];
const origin = 'http://127.0.0.1:8841';
const mime = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript' };
const now = new Date().toISOString();
const fiveDaysAgo = new Date(Date.parse(now) - 5 * 86400000).toISOString();

function team(project, name, state, roles) {
  const id = project + '/' + name;
  return {
    id, name, state, is_hub: project === 'shoal', founder: null,
    counts: { open: 1, in_progress: 1, blocked: 0, review: 0, done_today: 2 },
    focus: { id: 't1', title: 'Set the channel marks', agent: id + '/keeper' },
    agents: roles.map(([role, kind, processState]) => ({
      id: id + '/' + role, role, kind, state: processState, model: 'Claude Sonnet',
      branch: 'coast/marks', context_percent: 48, cpu_percent: 3.5, rss_kb: 20480, wrote_at: now,
      tasks: [{ id: 't1', class: 'design', status: 'in_progress', title: 'Set the channel marks', since: now }],
      approval: role === 'keeper' ? { since: now } : null,
    })),
  };
}

const first = team('shoal', 'Chart House', 'running', [
  ['keeper', 'lead', 'running'], ['reader', 'worker', 'running'], ['rigger', 'worker', 'stopped'],
]);
const second = team('bay', 'Chart House', 'orphaned', [
  ['lead', 'lead', 'stopped'], ['surveyor', 'worker', 'running'],
]);
const [keeper, reader] = first.agents;
first.agents.find(({ role }) => role === 'rigger').tasks = [
  { id: 't2', status: 'in_progress', title: 'Recheck the channel markers', since: fiveDaysAgo },
  { class: 'reading', status: 'blocked', title: 'Read the channel chart', since: now },
];
const snapshot = {
  at: now, stale_seconds: 0, problems: [],
  projects: [{ id: 'shoal', teams: [first] }, { id: 'bay', teams: [second] }],
  trouble: [
    { kind: 'approval', agent: keeper.id, team: first.id, text: 'Keeper requests permission', since: now, count: null },
    { kind: 'blocked', agent: reader.id, team: first.id, text: 'Reader needs charts', since: now, count: null },
    { kind: 'lead_down', agent: null, team: second.id, text: 'Lead is stopped', since: now, count: null },
    { kind: 'human_mail', agent: null, team: first.id, text: 'Unread mail', since: now, count: 3 },
  ],
};
const provisional = {
  ...snapshot,
  projects: snapshot.projects.map((project) => ({
    ...project,
    teams: project.teams.map((entry) => ({
      ...entry,
      state: null, counts: null, focus: null,
      agents: entry.agents.map((agent) => ({ ...agent, state: null, context_percent: null, wrote_at: null })),
    })),
  })),
  trouble: [], problems: [{ project: null, what: 'Live state is still being read.' }],
};

async function mockApi(page, initial) {
  let sample = initial;
  const events = [];
  await page.route(origin + '/**', async (route) => {
    const url = new URL(route.request().url());
    if (url.pathname === '/api/snapshot') return route.fulfill({ json: sample });
    if (url.pathname === '/api/events') {
      const after = Number(url.searchParams.get('after') ?? events.length);
      return route.fulfill({ json: { cursor: String(events.length), events: events.slice(after) } });
    }
    const file = resolve(web, url.pathname === '/' ? 'index.html' : url.pathname.replace(/^\/assets\//, ''));
    const contentType = mime[extname(file)];
    if (!file.startsWith(web + sep) || !contentType) return route.fulfill({ status: 404 });
    return route.fulfill({ path: file, contentType });
  });
  return { update(value) { sample = value; }, event(value) { events.push(value); } };
}

async function open(page) {
  await page.goto(origin + '/?theme=archipelago#key=generated-fixture');
  await page.locator('.bay-brand').waitFor();
}

async function refresh(page) {
  await page.evaluate(() => {
    window.dispatchEvent(new Event('pagehide'));
    window.dispatchEvent(new Event('pageshow'));
  });
}

async function picture(page, filename) {
  await page.screenshot({ path: join(output, filename + '.png') });
}

function monitor(page, errors) {
  page.on('pageerror', (error) => {
    errors.push(error.message);
    console.error('Map page error:', error.message);
  });
}

async function checkViews(page, api) {
  await open(page);
  await page.getByText(/Reading live state\.\.\./).waitFor();
  await page.getByRole('button', { name: 'What needs me not known yet' }).waitFor();
  await page.getByRole('button', { name: 'Messages for you not known' }).waitFor();
  await page.getByRole('button', { name: 'Find teams and agents' }).press('Enter');
  const search = page.getByRole('searchbox');
  const drawer = page.getByRole('region', { name: 'Directory' });
  const namesakes = drawer.getByRole('button', { name: /^Chart House/ });
  assert.equal(await namesakes.count(), 2);
  assert.equal(await drawer.getByText('Parked', { exact: true }).count(), 0);
  await search.fill('shoal chart house');
  assert.equal(await namesakes.count(), 1);
  await drawer.getByRole('button', { name: /keeper.*State not known yet/ }).waitFor();
  await picture(page, 'coast-provisional-1440');

  api.update(snapshot);
  await refresh(page);
  await page.getByText(/2 active teams · 3 running · 2 stopped/).waitFor();
  assert.equal(await search.inputValue(), 'shoal chart house');
  assert.ok(await search.evaluate((element) => element === document.activeElement));
  await namesakes.press('Enter');
  const teamDetail = page.getByRole('region', { name: 'Chart House' });
  await teamDetail.getByText('Current focus', { exact: true }).waitFor();
  await teamDetail.getByRole('button', { name: /stopped agent/ }).click();
  await teamDetail.getByRole('button', { name: /^rigger / }).waitFor();
  await teamDetail.getByRole('button', { name: /^rigger / }).click();
  const agentDetail = page.getByRole('region', { name: 'rigger' });
  await agentDetail.getByText('coast/marks', { exact: true }).waitFor();
  assert.equal(await agentDetail.getByRole('meter').getAttribute('aria-valuenow'), '48');
  const noClass = agentDetail.locator('.bay-section').filter({
    has: page.getByText('Recheck the channel markers', { exact: true }),
  });
  const noId = agentDetail.locator('.bay-section').filter({
    has: page.getByText('Read the channel chart', { exact: true }),
  });
  assert.equal(await noClass.locator('.bay-sub').textContent(), '5 d ago');
  assert.equal(await noId.locator('.bay-kicker').textContent(), 'Blocked');
  assert.doesNotMatch(await page.locator('.bay-ui').innerText(), /\bundefined\b/i);

  const urgency = page.getByRole('button', { name: 'What needs me 3' });
  await page.getByRole('button', { name: '3 messages for you' }).waitFor();
  for (const name of ['keeper', 'reader', 'Chart House', 'Unread mail']) {
    await urgency.press('Enter');
    await page.getByRole('region', { name, exact: true }).waitFor();
    assert.ok(await urgency.evaluate((element) => element === document.activeElement));
  }

  api.event({
    key: 'm1', kind: 'message', at: now, from: keeper.id, to: 'human',
    subject: 'Channel marks <draft>', status: null,
  });
  await page.getByRole('button', { name: 'Inspect latest event' }).click();
  const courier = page.getByRole('region', { name: 'Courier details' });
  await courier.getByText('Channel marks <draft>', { exact: true }).waitFor();
  await courier.getByText('Chart House/keeper · shoal', { exact: true }).waitFor();
  await courier.getByText('You', { exact: true }).waitFor();
  const overflow = await page.evaluate(async () => {
    const { createPanel } = await import('/assets/themes/coast/panel.js');
    const host = document.createElement('div');
    const panel = createPanel(host);
    panel.setOverflow(12);
    const label = host.querySelector('.bay-footer button').getAttribute('aria-label');
    panel.dispose();
    return label;
  });
  assert.equal(overflow, 'Activity, 12 without couriers');
  await picture(page, 'coast-courier-1440');
  assert.equal(await page.locator('.wm-ui').count(), 0);
}

async function captureReal(page) {
  if (!capture) return;
  const saved = JSON.parse(await readFile(capture, 'utf8'));
  const running = saved.projects.flatMap(({ teams }) => teams).find((entry) =>
    entry.state === 'running' && entry.agents.some((agent) => agent.state === 'running'));
  assert.ok(running, 'The captured sample has at least one active team');
  await mockApi(page, saved);
  await open(page);
  await page.getByText(/active teams? · .* running/).waitFor();
  await page.getByRole('button', { name: 'Find teams and agents' }).click();
  const directory = page.getByRole('region', { name: 'Directory' });
  await directory.getByRole('searchbox').fill(running.name);
  await directory.getByRole('button').filter({ has: page.getByText(running.name, { exact: true }) }).first().click();
  await page.getByRole('region', { name: running.name, exact: true }).waitFor();
  for (const width of [1440, 1024]) {
    if (page.viewportSize().width !== width) {
      const frames = await page.evaluate(() => window.coastDraws);
      await page.setViewportSize({ width, height: 850 });
      await page.waitForFunction((before) => window.coastDraws > before, frames);
    }
    await picture(page, 'coast-captured-' + width);
  }
}

async function main() {
  await mkdir(output, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM, args: ['--enable-unsafe-swiftshader'],
  });
  const errors = [];
  try {
    if (!process.env.COAST_CAPTURE_ONLY) {
      const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
      monitor(page, errors);
      page.setDefaultTimeout(20000);
      const api = await mockApi(page, provisional);
      await checkViews(page, api);
      await page.close();
      console.log('Coast passed: provisional and live snapshots, keyboard focus, project search, attention, overflow, and courier details.');
    }
    if (capture) {
      const page = await browser.newPage({ viewport: { width: 1440, height: 850 }, reducedMotion: 'reduce' });
      monitor(page, errors);
      page.setDefaultTimeout(45000);
      await page.addInitScript(() => {
        window.coastDraws = 0;
        const prototype = WebGL2RenderingContext.prototype;
        const draw = prototype.drawElements;
        prototype.drawElements = function (...args) {
          window.coastDraws += 1;
          return draw.apply(this, args);
        };
      });
      await captureReal(page);
      console.log('Captured-data page verified at 1440px and 1024px.');
    }
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
