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

async function check() {
  await mkdir(output, { recursive: true });
  const browser = await chromium.launch({ executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM });
  try {
    const desktop = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    const mobile = await browser.newPage({
      viewport: { width: 390, height: 844 }, isMobile: true, deviceScaleFactor: 1, hasTouch: true,
    });
    const errors = [];
    for (const page of [desktop, mobile]) page.on('pageerror', (error) => errors.push(error.message));
    await desktop.goto(url);
    await visible(desktop.getByRole('heading', { name: 'panel', exact: true }));
    assert.deepEqual(await desktop.locator('.wm-totals dd').allTextContents(), ['5', '12', '3']);
    assert.match(await desktop.locator('.wm-data-age').innerText(), /^Updated \d+ s ago$/);
    assert.equal(await desktop.getByRole('meter', { name: 'Context used' }).getAttribute('value'), '66');
    assert.equal(await desktop.locator('.wm-event-subject').first().textContent(), 'Scene and panel wiring');
    assert.equal(await desktop.locator('.wm-event-subject').last().textContent(), '<img src=x onerror=alert(1)>');
    assert.equal(await desktop.locator('.wm-ui img').count(), 0);
    assert.equal(await desktop.evaluate(() =>
      document.elementFromPoint(innerWidth / 2, innerHeight / 2).closest('.wm-ui')), null);
    await desktop.screenshot({ path: path.join(output, 'panel-desktop-light.png') });

    const search = desktop.getByRole('searchbox', { name: 'Search teams and agents' });
    assert.match(await desktop.getByRole('region', { name: 'Directory' }).locator('h3').first().innerText(), /^CTO/);
    const stoppedTeams = desktop.locator('.wm-stopped-teams');
    assert.equal(await stoppedTeams.evaluate((node) => node.open), false);
    await visible(desktop.getByText('Workbench', { exact: true }), false);
    await stoppedTeams.locator('summary').first().click();
    await visible(desktop.getByText('Workbench', { exact: true }));
    await visible(desktop.getByRole('button', { name: 'runner Stopped' }), false);
    await desktop.getByText('Workbench', { exact: true }).click();
    await visible(desktop.getByRole('button', { name: 'runner Stopped' }));
    await search.fill('runner');
    await visible(desktop.getByRole('button', { name: 'runner Stopped' }));
    await search.fill('feed');
    await visible(desktop.getByRole('button', { name: 'feed Running' }));
    assert.equal(await desktop.locator('.wm-member').count(), 1);
    await search.press('Tab');
    await desktop.keyboard.press('Tab');
    await desktop.keyboard.press('Enter');
    await visible(desktop.getByRole('heading', { name: 'feed', exact: true }));
    assert.equal(await desktop.getByRole('button', { name: 'feed Running' }).getAttribute('aria-pressed'), 'true');

    await desktop.getByRole('button', { name: /Approval Server has an approval/ }).click();
    await visible(desktop.getByRole('heading', { name: 'server', exact: true }));
    const beforeTeamFocus = await desktop.locator('canvas').evaluate((canvas) => canvas.toDataURL());
    await desktop.getByRole('button', { name: /Lead down Release/ }).click();
    const afterTeamFocus = await desktop.locator('canvas').evaluate((canvas) => canvas.toDataURL());
    assert.notEqual(beforeTeamFocus, afterTeamFocus);
    await desktop.getByRole('button', { name: 'Clear selection' }).click();
    await visible(desktop.getByRole('region', { name: 'Agent details' }), false);

    await desktop.goto(url + '?theme=dark&lost&issue');
    await visible(desktop.getByRole('status').getByText('Connection lost'));
    await desktop.locator('.wm-problems summary').click();
    await visible(desktop.getByText('lumen · Store busy'));
    await desktop.locator('.wm-problems summary').click();
    await desktop.screenshot({ path: path.join(output, 'panel-desktop-dark.png') });

    await desktop.goto(url + '?pending');
    await visible(desktop.getByRole('banner').getByText('Teams not known yet'));
    await visible(desktop.getByRole('region', { name: 'Directory' }).getByText('Teams not known yet'));
    await visible(desktop.getByRole('region', { name: 'Directory' }).getByText('Dashboard sampling'));
    await visible(desktop.getByRole('region', { name: 'Needs attention' }), false);
    await desktop.screenshot({ path: path.join(output, 'panel-before-first-sample.png') });

    await mobile.goto(url + '?theme=dark&lost');
    const dock = mobile.getByRole('navigation', { name: 'Map panels' });
    const directory = mobile.getByRole('region', { name: 'Directory' });
    const details = mobile.getByRole('region', { name: 'Agent details' });
    const attention = mobile.getByRole('region', { name: 'Needs attention' });
    await visible(attention);
    await visible(directory, false);
    await visible(mobile.getByRole('region', { name: 'Activity' }), false);
    await dock.getByRole('button', { name: 'Directory' }).tap();
    await visible(directory);
    await mobile.getByRole('searchbox').fill('panel');
    await mobile.getByRole('button', { name: 'panel Running' }).tap();
    await visible(details);
    await visible(directory, false);
    assert.equal(await mobile.evaluate(() => document.activeElement.textContent), 'Agent details');
    assert.equal(await mobile.evaluate(() => document.documentElement.scrollWidth), 390);
    const troubleBox = await attention.boundingBox();
    const detailBox = await details.boundingBox();
    assert.ok(troubleBox.y + troubleBox.height < detailBox.y);
    await mobile.screenshot({ path: path.join(output, 'panel-mobile-dark.png') });

    await dock.getByRole('button', { name: 'Activity' }).tap();
    await visible(mobile.getByRole('region', { name: 'Activity' }));
    await visible(details, false);
    await visible(attention);
    await dock.getByRole('button', { name: 'Activity' }).tap();
    await visible(mobile.getByRole('region', { name: 'Activity' }), false);
    await mobile.getByRole('button', { name: /Blocked Feed is waiting/ }).tap();
    await visible(details.getByRole('heading', { name: 'feed', exact: true }));
    assert.deepEqual(errors, []);
    console.log('Panel browser checks passed at 1440px and 390px');
  } finally {
    await browser.close();
  }
}

check().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
