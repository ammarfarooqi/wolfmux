// Usage: node coming-check.cjs WEB_DIR SCREENSHOTS
const assert = require('node:assert/strict');
const { mkdir } = require('node:fs/promises');
const { extname, join, resolve, sep } = require('node:path');
const { chromium } = require('playwright');

const web = resolve(process.argv[2]);
const output = resolve(process.argv[3]);
const origin = 'http://127.0.0.1:8841';
const mime = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript' };
const at = new Date(Date.now() - 24_000).toISOString();
const comingAt = new Date(Date.now() - 86_400_000).toISOString();
const project = 'harbor';
const teamId = project + '/Charts';
const agent = { id: teamId + '/surveyor', role: 'surveyor', state: 'running', kind: 'worker', model: 'Claude Sonnet',
  context_percent: 22, wrote_at: at, tasks: [], branch: 'harbor/charts', approval: null };
const team = { id: teamId, name: 'Charts', state: 'running', is_hub: true, agents: [agent],
  counts: { open: 0, in_progress: 0, blocked: 0, review: 0, done_today: 0 } };
const snapshot = { at, served_at: at, stale_seconds: 0, problems: [], trouble: [],
  recent_events: [], projects: [{ id: project, teams: [team] }] };
const rows = [
  { title: 'Map startup status', state: 'ready', target: '18:00' },
  { title: 'Cross-project task controls', state: 'building', target: '18:30' },
  { title: 'Better message previews', state: 'review', target: '19:00' },
  { title: 'Search by work item', state: 'planned', target: 'Tomorrow' },
];

async function fixture(page) {
  const requests = [];
  const sends = [];
  await page.route(origin + '/**', (route) => {
    const url = new URL(route.request().url());
    if (url.pathname === '/api/snapshot') {
      const now = Date.now();
      return route.fulfill({ json: { ...snapshot, at: new Date(now - 6_000).toISOString(),
        served_at: new Date(now).toISOString(), stale_seconds: 6 } });
    }
    if (url.pathname === '/api/session') return route.fulfill({ json: { token: 'fixture-session' } });
    if (url.pathname === '/api/send') {
      sends.push({ token: route.request().headers()['x-wolfmux-map-token'], body: route.request().postDataJSON() });
      return route.fulfill({ json: { status: 'stored', id: 'm12', copy: 'm14' } });
    }
    if (url.pathname === '/api/events') {
      return route.fulfill({ json: { cursor: '0', received_at: new Date().toISOString(), events: [] } });
    }
    if (url.pathname === '/api/coming') {
      requests.push({ key: route.request().headers()['x-wolfmux-map-key'], method: route.request().method() });
      return route.fulfill({ json: { updated: comingAt, items: rows } });
    }
    if (url.pathname === '/api/agent') return route.fulfill({ status: 404 });
    const file = resolve(web, url.pathname === '/' ? 'index.html' : url.pathname.replace(/^\/assets\//, ''));
    const type = mime[extname(file)];
    if (!type || !file.startsWith(web + sep)) return route.fulfill({ status: 404 });
    return route.fulfill({ path: file, contentType: type });
  });
  return { requests, sends };
}

async function check(browser, theme, width) {
  const page = await browser.newPage({ viewport: { width, height: width === 390 ? 844 : 900 }, reducedMotion: 'reduce' });
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  page.setDefaultTimeout(25000);
  try {
    const { requests, sends } = await fixture(page);
    await page.goto(origin + '/?theme=' + theme + '#key=coming-fixture');
    const coming = page.locator('.map-coming');
    const summary = coming.locator('summary');
    const title = coming.getByText('Map startup status', { exact: true });
    await summary.waitFor();
    assert.equal(await summary.innerText().then((text) => text.replace(/\s+/g, ' ')), 'Coming 4');
    assert.equal(await title.isVisible(), false);
    assert.deepEqual(requests, [{ key: 'coming-fixture', method: 'GET' }]);
    await page.screenshot({ path: join(output, '1830-coming-' + theme + '-collapsed-' + width + '.png') });

    await summary.press('Enter');
    await title.waitFor();
    await coming.getByText('Being built', { exact: true }).waitFor();
    await coming.getByText(/Updated .+ \d{2}:\d{2} · Over 2 hours old/).waitFor();
    await summary.press('Escape');
    assert.equal(await title.isVisible(), false);
    assert.equal(await summary.evaluate((node) => node === document.activeElement), true);

    const mapStatus = page.locator(theme === 'archipelago' ? '.bay-brand' : '.wm-data-age');
    await page.waitForFunction((selector) =>
      /Agents \d+ s ago/.test(document.querySelector(selector)?.textContent ?? ''),
    theme === 'archipelago' ? '.bay-brand' : '.wm-data-age');
    assert.doesNotMatch(await mapStatus.textContent(), /Old data/);

    if (theme === 'archipelago') {
      await page.getByRole('button', { name: 'Find teams and agents' }).click();
      await page.getByRole('searchbox').fill('surveyor');
      await page.getByRole('button', { name: /^surveyor / }).click();
    } else {
      await page.getByRole('button', { name: 'Directory', exact: true }).click();
      await page.locator('.wm-member').filter({ hasText: 'surveyor' }).click();
    }
    const drawer = page.locator(theme === 'archipelago' ? '.bay-drawer' : '.wm-detail');
    await drawer.waitFor();
    await summary.press('Space');
    await title.waitFor();
    const pane = await drawer.boundingBox();
    const list = await coming.boundingBox();
    assert.ok(list && pane && (list.x + list.width <= pane.x || pane.x + pane.width <= list.x ||
      list.y + list.height <= pane.y || pane.y + pane.height <= list.y), 'The list does not overlap the main panel');
    assert.ok(list.x >= 0 && list.y >= 0 && list.x + list.width <= width &&
      list.y + list.height <= page.viewportSize().height, 'The full list is within the viewport');
    if (theme === 'islands' && width === 390) {
      const legend = await page.locator('.wm-legend').boundingBox();
      assert.ok(pane.y + pane.height <= legend.y, 'The agent panel fits above the map key');
    }
    if (theme === 'archipelago') {
      const ping = drawer.locator('.bay-heading').getByRole('button', { name: 'Ping Charts surveyor' });
      const compose = drawer.locator('.bay-send');
      const copy = compose.getByText('Sent as ‘the map’, not as proven you. It approves nothing.', { exact: true });
      await ping.waitFor();
      assert.equal(await drawer.locator('.bay-scroll').evaluate((node) => node.scrollTop), 0);
      assert.equal(await compose.getByRole('button', { name: /^Ping / }).count(), 0);
      await ping.press('Enter');
      await drawer.locator('.bay-heading').getByText('Stored as m12 (copy m14)', { exact: true }).waitFor();
      assert.equal(sends.length, 1);
      assert.equal(sends[0].token, 'fixture-session');
      assert.equal(sends[0].body.text, 'The human is looking at you on the map: report your state to your lead');
      assert.equal(sends[0].body.agent, agent.id);
      await copy.scrollIntoViewIfNeeded();
      assert.equal(await ping.isVisible(), true);
      assert.equal(await ping.getAttribute('aria-disabled'), 'true');
      await page.screenshot({ path: join(output, '1830-ping-message-' + width + '.png') });
    }
    assert.deepEqual(errors, []);
    await page.screenshot({ path: join(output, '1830-coming-' + theme + '-open-' + width + '.png') });
  } finally {
    await page.close();
  }
}

(async () => {
  await mkdir(output, { recursive: true });
  const browser = await chromium.launch({ executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'] });
  try {
    for (const theme of ['archipelago', 'islands']) {
      for (const width of [1440, 390]) await check(browser, theme, width);
    }
    console.log('Coming verified and captured in both themes at 1440 px and 390 px.');
  } finally {
    await browser.close();
  }
})().catch((error) => { console.error(error); process.exitCode = 1; });
