const assert = require('node:assert/strict');
const { chromium } = require('playwright');

const [url, key, screenshot] = process.argv.slice(2);

async function main() {
  const browser = await chromium.launch({
    headless: true,
    executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'],
  });
  try {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    page.setDefaultTimeout(30000);
    const screenRequests = [];
    const terminalRequests = [];
    const errors = [];
    page.on('pageerror', (error) => errors.push(error.message));
    page.on('request', (request) => {
      const path = new URL(request.url()).pathname;
      if (path === '/api/live') screenRequests.push(request.url());
      if (path.startsWith('/api/term/')) terminalRequests.push(path);
    });
    await page.goto(url + '/?theme=archipelago#key=' + key);
    await page.getByRole('button', { name: 'Find teams and agents' }).click();
    const directory = page.getByRole('region', { name: 'Directory' });
    await directory.getByRole('searchbox').fill('cto');
    await directory.getByRole('button', { name: /^cto\b/ }).click();
    const team = page.getByRole('region', { name: 'cto', exact: true });
    await team.getByRole('button', { name: /^lead\b/ }).click();

    const drawer = page.getByRole('region', { name: 'lead', exact: true });
    await drawer.getByText('This lead has private memory, so the map does not show its screen.', { exact: true }).waitFor();
    assert.equal(await drawer.getByLabel('Agent screen').isVisible(), false);
    assert.equal(await drawer.getByRole('button', { name: /unlock|hide screen|show screen/i }).count(), 0);
    assert.ok(terminalRequests.every((path) => path === '/api/term/state'));

    const log = drawer.getByRole('log', { name: 'Messages' });
    await log.getByText('Can you send the handoff summary?', { exact: true }).waitFor();
    await log.getByText('I’ll send it after the review. <b>literal</b>', { exact: true }).waitFor();
    assert.equal(await log.locator('b').count(), 0);
    assert.equal(await log.getByText(/^Map · /).count(), 2);
    assert.equal(await log.getByText(/^lead · /).count(), 1);

    const field = drawer.getByRole('textbox', { name: 'Message', exact: true });
    await field.fill('Please put the open question first.');
    await field.press('Enter');
    await log.getByText('Please put the open question first.', { exact: true }).waitFor();
    process.stdout.write('sent\n');
    await log.getByText('The open question is first. <img src=x>', { exact: true }).waitFor();
    assert.equal(await log.locator('img').count(), 0);
    assert.equal(await log.locator('li').count(), 5);
    assert.equal(await drawer.getByText('Sent as the map. Approves nothing.', { exact: true }).isVisible(), true);
    assert.equal(screenRequests.length, 1);
    assert.deepEqual(errors, []);
    if (screenshot) await page.screenshot({ path: screenshot });
    process.stdout.write('done\n');
  } finally {
    await browser.close();
  }
}

main().catch((error) => { console.error(error); process.exitCode = 1; });
