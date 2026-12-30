const assert = require('node:assert/strict');
const { chromium } = require('playwright');

const [url, key, width, screenshot] = process.argv.slice(2);
const question = 'Hello <b>Map</b>\nsecond line';
const reply = 'Reply from the private pane <img src=x>';

async function main() {
  const browser = await chromium.launch({
    headless: true,
    executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'],
  });
  try {
    const page = await browser.newPage({ viewport: { width: Number(width), height: width === '390' ? 844 : 900 } });
    const errors = [];
    const sends = [];
    const screens = [];
    const terminal = [];
    let reads = 0;
    page.on('pageerror', (error) => errors.push(error.message));
    page.on('request', (request) => {
      const path = new URL(request.url()).pathname;
      if (path === '/api/send') sends.push(request.postDataJSON());
      if (path === '/api/chat') reads += 1;
      if (path === '/api/live') screens.push(request.url());
      if (path.startsWith('/api/term/')) terminal.push(path);
    });
    let firstAnswer = true;
    if (width === '390') await page.route('**/api/send', async (route) => {
      if (firstAnswer) {
        firstAnswer = false;
        await route.abort();
      } else await route.continue();
    });
    await page.goto(url + '/?theme=archipelago#key=' + key);
    await page.getByRole('button', { name: 'Find teams and agents' }).click();
    const directory = page.getByRole('region', { name: 'Directory' });
    await directory.getByRole('searchbox').fill('qa');
    const qa = directory.getByRole('button', { name: /^qa / });
    await qa.dispatchEvent('click');
    const drawer = page.getByRole('region', { name: 'qa', exact: true });
    await drawer.waitFor();
    await page.waitForTimeout(450);
    assert.equal(screens.length, 0);
    await drawer.getByRole('button', { name: 'Back to team' }).click();
    await page.getByRole('button', { name: 'Find teams and agents' }).click();
    await qa.click();
    await drawer.getByLabel('Agent screen').waitFor();
    const locked = drawer.getByText('Click or type here to unlock', { exact: true });
    await locked.waitFor();
    assert.ok(screens.length > 0);
    assert.ok(terminal.every((path) => path === '/api/term/state'));
    assert.equal(await drawer.getByRole('tab').count(), 0);
    if (screenshot) await page.screenshot({ path: screenshot.replace(/\.png$/, '-screen.png') });
    await drawer.getByText('Send a note', { exact: true }).click();
    await drawer.getByText('Write to this agent. Its answer appears here.', { exact: true }).waitFor();
    const field = page.getByRole('textbox', { name: 'Message', exact: true });
    await field.fill('Hello <b>Map</b>');
    await field.press('Shift+Enter');
    await page.keyboard.insertText('second line');
    assert.equal(await field.inputValue(), question);
    assert.equal(sends.length, 0);
    assert.equal(await page.getByRole('button', { name: 'Check message' }).count(), 0);
    await field.press('Enter');
    if (width === '390') {
      await page.getByText('It’s unknown whether this message was stored.', { exact: true }).waitFor();
      assert.equal(sends.length, 1);
      await Promise.all([
        page.waitForRequest((request) => new URL(request.url()).pathname === '/api/send'),
        page.getByRole('button', { name: 'Retry', exact: true }).click(),
      ]);
      assert.equal(sends.length, 2);
      assert.equal(sends[0].id, sends[1].id);
    }
    const log = page.getByRole('log', { name: 'Messages' });
    await log.getByText(question.replace('\n', ' '), { exact: true }).waitFor();
    assert.equal(await log.getByText(/WOLFMUX_HOME|Use the complete command below/).count(), 0);
    assert.equal(sends.length, width === '390' ? 2 : 1);
    const waiting = log.getByText('Sent', { exact: true });
    await waiting.waitFor();
    process.stdout.write('sent\n');
    await log.getByText(reply, { exact: true }).waitFor();
    await field.evaluate((textarea) => {
      const drawer = textarea.closest('.bay-scroll');
      const note = document.getElementById(textarea.getAttribute('aria-describedby'));
      if (Math.max(textarea.getBoundingClientRect().bottom, note.getBoundingClientRect().bottom) >
          drawer.getBoundingClientRect().bottom + 1)
        throw new Error('The composer or its identity note ends outside the visible drawer.');
    });
    assert.equal(await log.locator('img, b, style').count(), 0);
    assert.equal(await log.getByText(/^qa · /).count(), 1);
    if (screenshot) await page.screenshot({ path: screenshot });
    await page.getByRole('button', { name: 'Back to team', exact: true }).click();
    await field.waitFor({ state: 'detached' });
    const closed = reads;
    const screensAtClose = screens.length;
    await new Promise((resolve) => setTimeout(resolve, 2400));
    assert.equal(reads, closed);
    assert.equal(screens.length, screensAtClose);
    await page.getByRole('button', { name: 'Find teams and agents' }).click();
    await directory.getByRole('searchbox').fill('qa');
    await qa.click();
    await drawer.getByText('Send a note', { exact: true }).click();
    await log.getByText(reply, { exact: true }).waitFor();
    assert.equal(await log.locator('li').count(), 2);
    await drawer.getByRole('button', { name: 'Hide screen' }).click();
    await drawer.getByLabel('Agent screen').waitFor({ state: 'hidden' });
    const screensWhileHidden = screens.length;
    await page.waitForTimeout(1150);
    assert.equal(screens.length, screensWhileHidden);
    assert.deepEqual(errors, []);
    process.stdout.write('done\n');
  } finally {
    await browser.close();
  }
}

main().catch((error) => { console.error(error); process.exitCode = 1; });
