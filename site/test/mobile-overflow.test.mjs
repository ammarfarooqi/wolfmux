// No page may be wider than a phone screen. Measured in a real Chrome on the
// built site. With isMobile, window.innerWidth grows with the page, so the
// scroll width is compared with the viewport width we asked for.
import { frame } from '../lib/screenshots.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const siteDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const WIDTHS = [320, 360, 390, 430, 768, 1024, 1440];
const PAGES = {
  home: '/',
  capabilities: '/capabilities/',
  'quick start': '/wiki/quick-start/',
  installation: '/wiki/installation/',
  FAQ: '/wiki/faq/',
  troubleshooting: '/wiki/troubleshooting/',
  'wiki index': '/wiki/',
  reference: '/docs/',
  article: '/docs/adr/0004-dedicated-tmux-server/',
  notes: '/release-notes/',
  download: '/download/',
};
const TYPES = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.svg': 'image/svg+xml', '.woff2': 'font/woff2', '.png': 'image/png', '.jpg': 'image/jpeg', '.avif': 'image/avif', '.webp': 'image/webp' };

async function launch() {
  let chromium;
  try {
    ({ chromium } = await import('playwright-core'));
  } catch {
    return { skip: 'playwright-core is not installed (run npm ci in site/)' };
  }
  try {
    return { browser: await chromium.launch({ channel: 'chrome' }) };
  } catch (e) {
    return { skip: `system Chrome is not available (${String(e.message).split('\n')[0]})` };
  }
}

test('no page is wider than the screen at supported viewport widths', async (t) => {
  const { browser, skip } = await launch();
  if (skip) {
    t.skip(`SKIPPED, mobile overflow not checked: ${skip}`);
    return;
  }
  // Build as the site is published (base /wolfmux) into the normal site/dist, then serve it under that path.
  execFileSync(process.execPath, ['build.mjs'], { cwd: siteDir, stdio: 'pipe' });
  const root = path.join(siteDir, 'dist');
  const BASE = '/wolfmux';
  const server = http.createServer((req, res) => {
    const urlPath = decodeURIComponent(req.url.split('?')[0]);
    if (!urlPath.startsWith(BASE)) { res.writeHead(404); return res.end(); }
    let f = path.join(root, urlPath.slice(BASE.length));
    if (fs.existsSync(f) && fs.statSync(f).isDirectory()) f = path.join(f, 'index.html');
    if (!f.startsWith(root) || !fs.existsSync(f)) { res.writeHead(404); return res.end(); }
    res.writeHead(200, { 'content-type': TYPES[path.extname(f)] || 'application/octet-stream' });
    fs.createReadStream(f).pipe(res);
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const failures = [];
  try {
    for (const width of WIDTHS) {
      const ctx = await browser.newContext({ viewport: { width, height: 844 }, isMobile: width < 768, deviceScaleFactor: 2, reducedMotion: 'reduce' });
      for (const [name, url] of Object.entries(PAGES)) {
        const page = await ctx.newPage();
        const resp = await page.goto(base + BASE + url, { waitUntil: 'load' });
        if (!resp || !resp.ok()) {
          failures.push(`${name} at ${width}px: HTTP ${resp ? resp.status() : 'no response'} for ${url}`);
          await page.close();
          continue;
        }
        const capabilities = page.getByRole('navigation', { name: 'Main' }).getByRole('link', { name: 'Capabilities' });
        assert.ok(await capabilities.isVisible(), `${name} at ${width}px has no visible Capabilities link`);
        if (name === 'capabilities') {
          const wrapped = await page.locator('.command-word').evaluateAll((words) => words.flatMap((word) => {
            const range = document.createRange();
            range.selectNodeContents(word);
            return range.getClientRects().length > 1 ? [word.textContent] : [];
          }));
          assert.deepEqual(wrapped, [], `Command words break at ${width}px`);
        }
        await page.evaluate(() => document.fonts.ready);
        if ((await page.locator('main h1').count()) !== 1) failures.push(`${name} at ${width}px: expected one main heading`);
        if (url === '/') {
          assert.equal(await page.evaluate(() => document.getAnimations().length), 0);
          const teamwork = await page.locator('#teamwork').evaluate((section) => ({
            headingBottom: section.querySelector('h2').getBoundingClientRect().bottom,
            illustrationTop: section.querySelector('.loop').getBoundingClientRect().top,
          }));
          assert.ok(teamwork.illustrationTop >= teamwork.headingBottom, `Teamwork illustration overlaps the heading at ${width}px`);
          if ([320, 390, 1440].includes(width)) await checkOriginal(page, width);
        }
        const sw = await page.evaluate(() => document.documentElement.scrollWidth);
        if (sw > page.viewportSize().width) failures.push(`${name} at ${width}px: scrollWidth ${sw}`);
        await page.close();
      }
      await ctx.close();
    }
  } finally {
    await browser.close();
    server.close();
  }
  assert.deepEqual(failures, [], `pages wider than the screen:\n${failures.join('\n')}`);
});


// Supply both sources independently of which final files are in the checkout.
async function checkOriginal(page, width) {
  const pictures = { agent: { desktop: 'agent.png', phone: 'agent-phone.png', portrait: true } };
  const expected = width < 576 ? 'agent-phone.png' : 'agent.png';
  await page.route('**/assets/screenshots/*.png', (route) =>
    route.fulfill({ path: path.join(siteDir, 'assets/img/og.png'), contentType: 'image/png' }));
  const markup = frame('/wolfmux', 'agent', pictures, true);
  await page.locator('main').evaluate((el, html) => el.insertAdjacentHTML('beforeend', html), markup);
  const testFrame = page.locator('.frame').last();
  await testFrame.locator('img').evaluate((img) => img.decode());
  const link = testFrame.locator('a:visible');
  assert.equal(await link.count(), 1);
  assert.equal(await link.getAttribute('href'), '/wolfmux/assets/screenshots/' + expected);
  assert.equal(await testFrame.locator('img').evaluate((img) => img.currentSrc), await link.evaluate((a) => a.href));
  const original = page.url();
  await link.focus();
  await page.keyboard.press('Enter');
  await page.waitForURL('**/' + expected);
  await page.goto(original);
  await page.evaluate(() => document.fonts.ready);
}
