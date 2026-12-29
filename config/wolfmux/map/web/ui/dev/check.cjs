// Serve web/ via Python and set NODE_PATH to the kit node_modules directory.
// Usage: node check.cjs [preview URL] [screenshot directory]
const assert = require('node:assert/strict');
const path = require('node:path');
const { mkdir } = require('node:fs/promises');
const { chromium } = require('playwright');

const url = process.argv[2] || 'http://127.0.0.1:8040/ui/dev/';
const output = process.argv[3] || '.';

async function visible(locator, expected = true) {
  await locator.waitFor({ state: expected ? 'visible' : 'hidden' });
}

async function shot(page, name) {
  await page.screenshot({ path: path.join(output, name + '.png') });
}

async function check() {
  await mkdir(output, { recursive: true });
  const browser = await chromium.launch({ executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM });
  try {
    const desktop = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    const compact = await browser.newPage({ viewport: { width: 1024, height: 768 } });
    const mobile = await browser.newPage({
      viewport: { width: 390, height: 844 }, isMobile: true, deviceScaleFactor: 1, hasTouch: true,
    });
    const errors = [];
    for (const page of [desktop, compact, mobile]) {
      page.setDefaultTimeout(6000);
      page.on('pageerror', (error) => errors.push(error.message));
    }

    await desktop.goto(url);
    const legend = desktop.getByRole('region', { name: 'Map key' });
    const drawer = desktop.getByRole('region', { name: 'Directory' });
    const directoryButton = desktop.getByRole('button', { name: 'Directory' });
    await visible(legend);
    await visible(legend.getByText('Backpack = context use'));
    await visible(legend.getByText('Agent activity'));
    await visible(legend.getByText('No write in the last minute'));
    await visible(legend.getByText('Desk: from task title, role or task class. Lock: security task.'));
    assert.equal(await legend.locator('.wm-model-mark').count(), 6);
    await visible(drawer, false);
    await visible(desktop.getByRole('region', { name: 'Agent details' }), false);
    assert.deepEqual(await desktop.locator('.wm-totals dd').allTextContents(), ['5', '12', '3']);
    assert.match(await desktop.locator('.wm-data-age').innerText(), /^Updated \d+ s ago$/);
    assert.equal(await desktop.locator('.wm-event-subject').first().textContent(), 'lead sent a message: The western quay is ready');
    assert.equal(await desktop.locator('.wm-event-subject').last().textContent(),
      'keeper sent a message: <img src=x onerror=alert(1)>');
    assert.equal(await desktop.locator('.wm-ui img').count(), 0);
    assert.equal(await desktop.evaluate(() =>
      document.elementFromPoint(innerWidth / 2, innerHeight / 2).closest('.wm-ui')), null);
    await shot(desktop, 'islands-desktop');

    await directoryButton.focus();
    await desktop.keyboard.press('Enter');
    const search = drawer.getByRole('searchbox', { name: 'Search teams and agents' });
    await visible(search);
    assert.equal(await search.evaluate((input) => document.activeElement === input), true);
    const searchBox = await search.boundingBox();
    const drawerBox = await drawer.boundingBox();
    assert.ok(searchBox.width > drawerBox.width - 30);
    assert.match(await drawer.locator('h3').first().innerText(), /^Harbour/);
    const namesakes = drawer.getByRole('button', { name: /^Chart House / });
    assert.deepEqual(await namesakes.locator('.wm-project').allTextContents(), ['forest', 'lumen']);
    await search.fill('LUMEN chart house');
    assert.deepEqual(await namesakes.locator('.wm-project').allTextContents(), ['lumen']);
    await search.clear();
    const stoppedTeams = drawer.locator('.wm-stopped-teams');
    assert.equal(await stoppedTeams.evaluate((node) => node.open), false);
    await stoppedTeams.locator('summary').first().click();
    await visible(drawer.getByText('Dry Dock', { exact: true }));
    await visible(drawer.getByRole('button', { name: 'rigger Stopped' }), false);
    await drawer.getByText('Dry Dock', { exact: true }).click();
    await visible(drawer.getByRole('button', { name: 'rigger Stopped' }));
    await search.fill('maker');
    await search.press('Tab');
    await desktop.keyboard.press('Tab');
    await desktop.keyboard.press('Enter');
    const agent = desktop.getByRole('region', { name: 'Agent details' });
    await visible(agent.getByRole('heading', { name: 'maker', exact: true }));
    await visible(agent.getByText('forest', { exact: true }));
    await visible(drawer, false);
    assert.equal(await agent.getByRole('meter', { name: 'Context used' }).getAttribute('value'), '66');
    await visible(agent.getByText('t101 · Design'));
    assert.equal(await desktop.evaluate(() => document.activeElement.textContent), 'Agent details');
    await shot(desktop, 'islands-agent');

    await desktop.getByRole('button', { name: 'Clear selection' }).click();
    await visible(agent, false);
    await directoryButton.click();
    await search.fill('forest Chart House');
    await drawer.getByRole('button', { name: /^Chart House .*Running/ }).click();
    const team = desktop.getByRole('region', { name: 'Team details' });
    await visible(team.getByRole('heading', { name: 'Chart House' }));
    await visible(team.getByText('forest', { exact: true }));
    await visible(team.getByText('Mark a path across the bay'));
    await visible(team.getByText('Done today'));
    await visible(team.getByRole('button', { name: 'cartographer Running' }));
    await shot(desktop, 'islands-team');

    await desktop.getByRole('button', { name: 'maker reported: Review the quay signs' }).click();
    const courier = desktop.getByRole('region', { name: 'Courier details' });
    await visible(courier.getByText('Chart House/maker'));
    await visible(courier.getByText('Chart House/lead'));
    await visible(courier.getByText('Review the quay signs'));

    await compact.goto(url + '?theme=dark&lost&overflow&missing');
    await visible(compact.getByText('Connection lost', { exact: true }));
    await visible(compact.getByText('7 without couriers'));
    const attention = compact.getByRole('button', { name: 'What needs me 3' });
    await visible(attention);
    const unread = compact.getByText('3 messages for you', { exact: true });
    await visible(unread);
    assert.equal((await attention.boundingBox()).height, (await unread.boundingBox()).height);
    const cameraBefore = await compact.locator('canvas').evaluate((canvas) => canvas.toDataURL());
    await attention.press('Enter');
    await visible(compact.getByRole('heading', { name: 'keeper', exact: true }));
    await visible(compact.getByText('Approval pending · Keeper requested permission'));
    assert.notEqual(await compact.locator('canvas').evaluate((canvas) => canvas.toDataURL()), cameraBefore);
    await attention.press('Enter');
    await visible(compact.getByRole('heading', { name: 'scout', exact: true }));
    await attention.press('Enter');
    const wharf = compact.getByRole('region', { name: 'Team details' });
    await visible(wharf.getByRole('heading', { name: 'Wharf', exact: true }));
    await visible(wharf.getByText('not known', { exact: true }).first());
    const noticeBox = await compact.getByText('Lead down · Wharf has running workers').boundingBox();
    const wharfBox = await wharf.boundingBox();
    assert.ok(noticeBox.y + noticeBox.height <= wharfBox.y);
    await shot(compact, 'islands-compact-dark');
    await attention.press('Enter');
    await visible(compact.getByText('Unread mail · 3 unread messages for you'));
    await visible(wharf, false);
    await attention.press('Enter');
    await visible(compact.getByRole('heading', { name: 'keeper', exact: true }));
    assert.equal(await compact.evaluate(() => document.documentElement.scrollWidth), 1024);

    await desktop.goto(url + '?invalidstatus');
    await desktop.getByRole('button', { name: 'lead updated: Synthetic non-string status' }).click();
    await visible(courier.getByText('not known', { exact: true }));

    await desktop.goto(url + '?mailonly');
    await desktop.getByRole('button', { name: 'What needs me 0' }).press('Enter');
    await visible(desktop.getByText('Unread mail · 3 unread messages for you'));

    await desktop.goto(url + '?pending');
    await visible(desktop.getByRole('banner').getByText('Teams not known yet'));
    await desktop.getByRole('button', { name: 'Directory' }).click();
    await visible(drawer.getByText('Teams not known yet'));
    await visible(drawer.getByText('Dashboard sampling'));
    await desktop.keyboard.press('Escape');
    await visible(drawer, false);

    await desktop.goto(url + '?provisional');
    await desktop.getByRole('button', { name: 'Directory' }).click();
    assert.deepEqual(await desktop.locator('.wm-totals dd').allTextContents(), ['5', '—', '—', '15']);
    assert.equal(await drawer.locator('.wm-stopped-teams').count(), 0);
    assert.equal(await drawer.locator('.wm-member .wm-state').filter({ hasText: 'State not known yet' }).count(), 15);
    const unknownNeeds = desktop.getByRole('button', { name: 'What needs me not known yet' });
    assert.ok(await unknownNeeds.isDisabled());
    assert.equal(await unknownNeeds.locator('.wm-need-count').textContent(), '—');
    assert.equal(await desktop.locator('.wm-unread').textContent(), '— messages for you');
    assert.equal(await desktop.locator('.wm-unread').getAttribute('aria-label'), 'Messages for you not known yet');
    const reading = desktop.getByText('Reading live state...', { exact: true });
    await visible(reading);
    assert.equal(await reading.evaluate((node) => getComputedStyle(node).color),
      await desktop.locator('.wm-freshness').evaluate((node) => getComputedStyle(node).color));
    await visible(desktop.getByText('1 data issue', { exact: true }), false);
    await shot(desktop, 'islands-provisional-state');
    await desktop.evaluate(() => window.dispatchEvent(new CustomEvent('map-preview-sample', { detail: 'partial' })));
    assert.deepEqual(await desktop.locator('.wm-totals dd').allTextContents(), ['5', '7', '1', '7']);
    assert.equal(await drawer.locator('.wm-member .wm-state').filter({ hasText: 'State not known yet' }).count(), 7);
    await visible(desktop.getByRole('button', { name: 'What needs me 0' }));
    await visible(desktop.getByText('0 messages for you', { exact: true }));
    await desktop.evaluate(() => window.dispatchEvent(new CustomEvent('map-preview-sample')));
    assert.deepEqual(await desktop.locator('.wm-totals dd').allTextContents(), ['5', '12', '3']);
    await visible(drawer.getByText('Stopped teams (1)', { exact: true }));
    await visible(desktop.getByRole('button', { name: 'What needs me 3' }));

    await mobile.goto(url);
    await visible(mobile.getByRole('region', { name: 'Map key' }));
    await mobile.getByRole('button', { name: 'Directory' }).tap();
    const mobileDrawer = mobile.getByRole('region', { name: 'Directory' });
    await mobileDrawer.getByRole('searchbox').fill('maker');
    await mobileDrawer.getByRole('button', { name: 'maker Running' }).tap();
    await visible(mobile.getByRole('region', { name: 'Agent details' }));
    await visible(mobileDrawer, false);
    assert.equal(await mobile.evaluate(() => document.documentElement.scrollWidth), 390);
    await shot(mobile, 'islands-mobile');

    assert.deepEqual(errors, []);
    console.log('Islands panel browser checks passed at 1440px, 1024px and 390px');
  } finally {
    await browser.close();
  }
}

check().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
