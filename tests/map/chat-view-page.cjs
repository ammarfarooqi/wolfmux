// The locked private screen can appear after the chat was opened. The newest answer must stay in view.
const assert = require('node:assert/strict');
const { chromium } = require('playwright');

const [url, key, size, screenshot] = process.argv.slice(2);
const [width, height] = size.split('x').map(Number);

async function main() {
  const browser = await chromium.launch({
    headless: true,
    executablePath: process.env.WOLFMUX_PREVIEW_CHROMIUM,
    args: ['--enable-unsafe-swiftshader', '--use-mock-keychain', '--password-store=basic'],
  });
  try {
    const page = await browser.newPage({ viewport: { width, height }, reducedMotion: 'reduce', bypassCSP: true });
    page.setDefaultTimeout(40000);
    let agent = null;
    let isNamed = false;
    page.on('request', (request) => {
      const address = new URL(request.url());
      if (address.pathname === '/api/chat') agent = address.searchParams.get('agent');
    });
    await page.route('**/api/term/state', async (route) => {
      const response = await route.fetch();
      const data = await response.json().catch(() => ({}));
      await route.fulfill({ status: 200, json: { ...data, ...(isNamed && { private_agent: agent }) } });
    });
    await page.goto(url + '/?theme=archipelago#key=' + key);
    // Not every WebKit moves the scroll position by itself when something appears above.
    await page.addStyleTag({ content: '* { overflow-anchor: none !important }' });
    await page.getByRole('button', { name: 'Find teams and agents' }).click();
    const directory = page.getByRole('region', { name: 'Directory' });
    await directory.getByRole('searchbox').fill('cto');
    await directory.getByRole('button', { name: /^cto\b/ }).click();
    await page.getByRole('region', { name: 'cto', exact: true }).getByRole('button', { name: /^lead\b/ }).click();
    const drawer = page.getByRole('region', { name: 'lead', exact: true });
    const log = drawer.getByRole('log', { name: 'Messages' });
    const isInView = (text) => page.waitForFunction((words) => {
      const row = [...document.querySelectorAll('.bay-chat-bubble')].find((node) => node.textContent === words);
      if (!row) return false;
      const { top, bottom } = row.getBoundingClientRect();
      return ['.bay-scroll', '.bay-chat-scroll'].every((name) => {
        const box = document.querySelector(name).getBoundingClientRect();
        return top >= box.top - 1 && bottom <= box.bottom + 1;
      });
    }, text, { timeout: 10000 });

    await isInView('The first answer.');
    isNamed = true;
    const unlock = drawer.getByRole('button', { name: 'Unlock to open private screen', exact: true });
    await unlock.waitFor();
    await isInView('The first answer.');
    assert.equal(await log.getByText(/^Read by lead · /).count(), 1);
    if (screenshot) await page.screenshot({ path: screenshot });
    process.stdout.write('open\n');
    await isInView('The second answer.');
    assert.equal(await page.getByRole('button', { name: /^New answer/ }).count(), 0);

    // An answer that he cannot see is announced in readable words, and only seeing it ends the notice.
    await page.setViewportSize({ width: 390, height: 844 });
    await drawer.getByRole('textbox', { name: 'Message', exact: true }).evaluate((node) => { node.style.height = '420px'; });
    const list = page.locator('.bay-chat-scroll');
    const pane = page.locator('.bay-scroll');
    await list.evaluate((node) => { node.scrollTop = 0; });
    process.stdout.write('away\n');
    const news = page.getByRole('button', { name: 'New answer from lead', exact: true });
    await news.waitFor();
    for (const act of ['rest', 'hover', 'focus']) {
      if (act !== 'rest') await news[act]();
      const ratio = await news.evaluate((node) => {
        const { color, backgroundColor } = getComputedStyle(node);
        const [ink, ground] = [color, backgroundColor].map((value) => {
          const [red, green, blue, alpha = 1] = value.match(/[\d.]+/g).map(Number);
          if (alpha !== 1) return NaN;
          return [red, green, blue].map((part) => part / 255)
            .map((part) => part <= 0.04045 ? part / 12.92 : ((part + 0.055) / 1.055) ** 2.4)
            .reduce((sum, part, index) => sum + part * [0.2126, 0.7152, 0.0722][index], 0);
        });
        return (Math.max(ink, ground) + 0.05) / (Math.min(ink, ground) + 0.05);
      });
      assert.ok(ratio >= 4.5, `${act}: ${ratio}`);
    }
    // The list stands at its end, but the drawer shows only the message field below it.
    await pane.evaluate((node) => { node.scrollTop = node.scrollHeight; });
    await list.evaluate((node) => { node.scrollTop = node.scrollHeight; });
    await page.waitForTimeout(150);
    assert.equal(await news.count(), 1);
    await news.click();
    await isInView('The third answer.');
    await news.waitFor({ state: 'detached' });
    await page.waitForTimeout(300);
    await isInView('The third answer.');
    process.stdout.write('done\n');
  } finally {
    await browser.close();
  }
}

main().catch((error) => { console.error(error); process.exitCode = 1; });
