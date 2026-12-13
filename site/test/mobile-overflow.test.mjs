// No page may be wider than a phone screen. Measured in a real Chrome on the
// built site. With isMobile, window.innerWidth grows with the page, so the
// scroll width is compared with the viewport width we asked for.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const siteDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const WIDTHS = [360, 390, 430, 768];
const PAGES = { home: '/', 'quick start': '/wiki/quick-start/', 'wiki index': '/wiki/', reference: '/docs/' };
const TYPES = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.svg': 'image/svg+xml', '.woff2': 'font/woff2', '.png': 'image/png', '.jpg': 'image/jpeg' };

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

test('no page is wider than the screen on a phone', async (t) => {
  const { browser, skip } = await launch();
  if (skip) {
    t.skip(`SKIPPED, mobile overflow not checked: ${skip}`);
    return;
  }
  // Build with no base path so the server can serve dist from its root.
  const dist = fs.mkdtempSync(path.join(process.env.TMPDIR || '/tmp', 'wolfmux-site-'));
  execFileSync(process.execPath, ['build.mjs'], {
    cwd: siteDir,
    env: { ...process.env, SITE_BASE: '', SITE_OUT: dist },
    stdio: 'pipe',
  });
  const root = fs.existsSync(path.join(dist, 'index.html')) ? dist : path.join(siteDir, 'dist');
  const server = http.createServer((req, res) => {
    let f = path.join(root, decodeURIComponent(req.url.split('?')[0]));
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
      const ctx = await browser.newContext({ viewport: { width, height: 844 }, isMobile: true, deviceScaleFactor: 2 });
      for (const [name, url] of Object.entries(PAGES)) {
        const page = await ctx.newPage();
        await page.goto(base + url, { waitUntil: 'load' });
        const sw = await page.evaluate(() => document.documentElement.scrollWidth);
        if (sw > page.viewportSize().width) failures.push(`${name} at ${width}px: scrollWidth ${sw}`);
        await page.close();
      }
      await ctx.close();
    }
  } finally {
    await browser.close();
    server.close();
    fs.rmSync(dist, { recursive: true, force: true });
  }
  assert.deepEqual(failures, [], `pages wider than the screen:\n${failures.join('\n')}`);
});
